# 00. Architecture contract

This document settles what the subsystem specs share: package boundaries, the error model, lifetimes, effects, versioning, the build pipeline, distribution and toolchain pinning. Specs 01 and up own their interiors. If a spec needs to break a rule here, change the rule here first.

**Evidence.** Blood 0.0.19; compiler and std source cited at commit `ffbc467`; pgrx 0.20.1. Paths are relative to those repositories.

- **RAN**: compiled, and executed unless the text says "checked". macOS arm64, and mostly Linux x86-64. The suites that took over from the probes also ran on Linux arm64.
- **VERIFIED**: read in source, at the symbol cited.
- **ASSUMED**: neither. Each has a probe in [section 11](#11-probes).

`P1` to `P6` and `F1` to `F10` refer to [PROBES.md](PROBES.md). `A1` and up are this document's probes.

## 0. Decisions at a glance

| # | Decision | Section |
|---|---|---|
| D1 | Five Blood packages per build: `pgsys` (raw, generated), `pgood` (core, hand-written), `pgapi` (generated services over Postgres's own APIs), the author's, and generated glue. | 2 |
| D2 | The build runs in a generated workspace, one per Postgres major. Blood never compiles the author's tree directly. | 6 |
| D3 | `@pg.*` annotations are PGOOD's, not Blood's. A position-preserving projection removes them, so diagnostics need only a path change. | 6 |
| D4 | Every C-to-Blood entry has a generated C entry point. Every Blood-to-Postgres call that can throw goes through a generated C wrapper that returns the error. | 3 |
| D5 | A caught Postgres error **waits**, and is raised when the function returns, unless the author recovers from it by name. Swallowing it by accident does not work. | 3.4 |
| D6 | A trap skips `defer`. The `ERROR` that follows cleans up what Postgres's abort releases, and nothing repairs the rest. | 3.5 |
| D7 | No Blood closure is ever passed to C. A trap inside one ends the backend. | 3.6 |
| D8 | Memory contexts are `linear` values. Postgres data carries a view of its context, and Blood's checker rejects use after reset or delete. | 4 |
| D9 | Postgres capabilities are Blood services, named one by one in a signature. There is no catch-all bundle. `std.Unsafe` stops at PGOOD's layers. | 5 |
| D10 | `pgood`, the C helper and the rules ship as source with the tool. `pgsys` and `pgapi` are generated for each Postgres install and cached. All become local members of the generated workspace. | 7 |
| D11 | Each PGOOD release pins exactly one Blood version. | 8 |
| D12 | Library namespaces are `pgood`, `pgapi` and `pgsys`, never `pg`, which Blood's own Postgres client uses. | 6.1 |
| D13 | Code that runs while Postgres is already handling an error gets no service that could disturb that error. | 3.5 |
| D14 | No logic in C, no hand-written C, no run-time checks for misuse, and no repair of Postgres's state after an error ([REQUIREMENTS.md](REQUIREMENTS.md)). | 2.3, 3 |

## 1. What an extension looks like

### 1.1 Layout

```text
geo/
  package.blood        the author's Blood manifest
  pgood.toml           Postgres versions, extension metadata (spec 06)
  src/geo.blood
  sql/                 hand-written and upgrade SQL (spec 04)
  .pgood/              generated, ignored by git
```

```blood
Package {
    name: "geo"
    src: "src"
    caps: []
    deps: [Dep { name: "pgood", allow_ffi: true }]
    ffi: Ffi {}
}
```

- An extension that calls Postgres internals adds `Dep { name: "pgapi", allow_ffi: true }`; the template includes it.
- `ffi: Ffi {}` is needed only for raw access (`needs { pgsys.Raw }`). Without it the compiler refuses `std.Unsafe` anywhere in the package (A2, RAN).
- `caps: []` means no files, network, processes, clock or threads. The template writes it. The glue package copies the author's `caps`, and Blood rejects a glue root that provides a capability it does not declare (A9, checked). An extension that wants the network says so in its manifest.
- `allow_ffi: true` on the `pgood` edge is required even when the author's package has no `ffi`. Each package needs one unbroken chain of such edges from the glue root, and one is enough; with none, `pgood` itself loses `std.Unsafe` (`pkg_table` in `compiler/drive_core/workspace/authority.blood`; A2, RAN).

### 1.2 Source

After projection for 16 and for 17, this file type-checks and builds against a stub `pgood` with these signatures, and its `test` block passes (A8). The stubs do not prove the features behind them.

```blood
/// Points, distances and a few server features in one small extension.
namespace geo

/// Fixed-length, stored as is: Postgres hands us a pointer and we borrow it.
@pg.type(name: "geo_point", align: "double")
@repr(C) @derive(Copy, Eq)
pub struct Point { pub x: f64, pub y: f64 }

impl pgood.InOut for Point {
    fn parse(s: str) -> Point fails { pgood.Error } {
        let at = s.find(",") catch { NotFound {} => fail bad_point(s) }
        Point { x: number(s[0..at])?, y: number(s[at + 1..])? }
    }
    fn print(p: Point, mut out: str) { out.push("${p.x},${p.y}") }
}

priv fn number(s: str) -> f64 fails { pgood.Error } {
    std.num.parse_f64(s.trim()) catch { std.Malformed { .. } => fail bad_point(s) }
}

priv fn bad_point(s: str) -> pgood.Error {
    pgood.Error.new(pgood.INVALID_TEXT, "invalid geo_point: \"$s\"")
}

/// Settings are a service, so tests can supply their own layer.
@pg.settings(prefix: "geo")
pub service Settings {
    @pg.guc(default: 1000, min: 1, max: 100000, doc: "Most rows geo_grid may return.")
    fn max_rows() -> i32;
}

@pg.fn(name: "geo_distance", immutable, strict, parallel_safe)
pub fn distance(a: view Point, b: view Point) -> f64 {
    let dx = a.x - b.x
    let dy = a.y - b.y
    (dx * dx + dy * dy).sqrt()
}

/// Borrows its argument. The text is built in Blood, then copied once into `cx`.
@pg.fn(name: "geo_label", immutable, strict)
pub fn label(cx: pgood.Context, name: pgood.Text) -> pgood.Text from { cx } needs { pgood.Mem } fails { pgood.Error } {
    let who = name.as_str()?
    cx.text("place: $who")?
}

/// SPI. A failed query becomes a `fails` value, then the original Postgres ERROR.
@pg.fn(name: "geo_places", stable)
pub fn places() -> i64 needs { pgood.Spi } fails { pgood.Error } {
    pgood.Spi.get_i64("select count(*) from geo_places")?
}

/// geo_grid(int) returns table (n int8, p geo_point)
@pg.fn(name: "geo_grid", strict, returns_table: "n, p")
pub fn grid(side: i32, mut out: pgood.Rows<(i64, Point)>) needs { pgood.Mem, Settings } fails { pgood.Error } {
    let n = side.to_i64()
    if n < 0 || n * n > Settings.max_rows().to_i64() { fail pgood.Error.new(pgood.INVALID_TEXT, "grid too large") }
    for i in 0..n * n { out.push((i, Point { x: (i % n).to_f64(), y: (i / n).to_f64() }))? }
}

/// Raw access: `pgsys.Raw` in the signature, `ffi: Ffi {}` in the manifest.
@pg.fn(name: "geo_refcount", stable, strict)
pub fn refcount(rel: pgsys.Oid) -> i32 needs { pgsys.Raw } fails { pgood.Error } {
    let r = pgsys.table_open(rel, 1)?
    let n = r.read().rd_refcnt
    pgsys.table_close(r, 1)?
    n
}

@pg.only(min: 17)
priv fn explain_option() -> str { "serialize" }
@pg.only(max: 16)
priv fn explain_option() -> str { "settings" }

/// An owned `str` result costs one copy.
@pg.fn(name: "geo_explain_option", immutable)
pub fn explain() -> str { explain_option() }

@pg.test
pub fn test_distance_in_sql() needs { pgood.Spi } fails { pgood.Error } {
    assert pgood.Spi.get_i64("select geo_distance('0,0', '3,4')::int8")? == 5
}

test "distance is pure Blood" {
    assert distance(Point { x: 0.0, y: 0.0 }, Point { x: 3.0, y: 4.0 }) == 5.0
}
```

What the author can read off a signature:

| Signature | Meaning |
|---|---|
| no `needs` | Pure Blood. Runs in `blood test` with no server. |
| `needs { pgood.Mem }`, `needs { pgood.Spi }` | Allocates Postgres memory; runs SQL. Both through safe APIs. |
| `needs { pgapi.access_table }` | Calls the functions of `access/table.h`, with errors and ownership handled. |
| `needs { pgsys.Raw }` | Dereferences raw pointers or calls the C API. |
| `fails { pgood.Error }` | May raise an `ERROR`. |
| `cx: pgood.Context`, first parameter | The caller's result context. Glue supplies it; it is not an SQL argument. |
| `-> pgood.Text from { cx }` | The result lives in `cx`. Returning it copies nothing; spec 03's builder also removes the copy into `cx`. |

`grid` writes to a sink because a Blood closure cannot be stored, so there is no lazy iterator to hold between calls. The default is a tuplestore in materialize mode. Value-per-call SRFs need state that outlives a call and are a spec-level design.

## 2. Packages

### 2.1 Runtime packages

```text
   geo_glue     generated: @export bodies, provides, settings layers
      |
     geo        the author's package
      |
    pgapi       generated per install: services, hooks, callback tables
      |
    pgood       hand-written core: errors, contexts, SQL values
      |
    pgsys       generated per install: types, constants, guarded calls
```

Each package may use any package below it, not only the next one.

| Package | Written by | `ffi` | May hold `std.Unsafe` | Contents |
|---|---|---|---|---|
| `pgsys` | bindgen (01) | yes | yes | `@repr(C)` types, constants, one `extern service` per header, guarded calls, `bundle Raw`, C wrappers, `pgood.h` and `pgood.c` |
| `pgood` | hand (02, 03, 05) | yes | in layers | errors, SQL value conversion, memory contexts, and nothing else that names a part of Postgres. SPI, settings, workers and shared memory (05) join in the next version |
| `pgapi` | bindgen from `rules/` (07) | yes | in layers | one service per header, owned handles, borrowed references, hooks, callback tables |
| author's | author | optional | only with `ffi` | the extension |
| `<ext>_glue` | generator (04) | yes | yes, at roots | one `@export` per entry, plus the C entry points beside it |

The structure without `pgapi` was compiled, linked and run inside Postgres 16.15 and 18.6 (A1). The generated `pgapi` shape was compiled, linked and run against C stubs (F7), and the whole of 18.6 in that shape type-checks (F8). A package needs its own `ffi` declaration for its layers to hold `std.Unsafe`, so `pgapi` has one (F8).

Rules:

1. Dependencies point down only, so `pgood` cannot use `pgapi`. What the core needs from Postgres it calls through `pgsys`. `pgsys` wrappers need the error type, so the `pgsys` *package* declares `pgood.Error` and its constructors in `namespace pgood`. A Blood package may declare names in another namespace, and A1 ran this way. The type has one name everywhere, and Blood has no plain type aliases to give it a second (`type X = Y` needs a `where` rule; RAN).
2. Only the glue package contains `@export`, apart from one drop function per library that 02 section 6.4 puts in glue as well. Only glue writes `provide { std.Unsafe }`.
3. Glue is the only root with `ffi`. The schema program (`<ext>_schema`, 04) is a second root and has none. Blood grants `ffi` only along `allow_ffi` edges from a root, and a root is a member nobody depends on.
4. The author may add `extern service`s and C sources for a third-party library under the author's own `ffi`. Postgres symbols go through `pgsys`.

**An honest limit.** "No `ffi`" proves the package never dereferences a raw pointer. It does not prove that it makes no raw calls: a package without `ffi` can still name one of `pgsys`'s extern services and call it with a bad integer (A2, checked). `pgood check` therefore rejects any of them outside `pgsys`, `pgood`, `pgapi` and glue. There is one per header, so the lint reads the list the generator writes. That is a lint, not a language guarantee.

### 2.2 Repository

```text
  runtime/      pgood/: the hand-written part of every extension
  rules/        what the headers do not say, with evidence (07)
  tool/         the pgood command
  examples/     each a real extension, each tested on every major
  probes/       the conformance suite (section 8)
  docs/plan/
```

[PACKAGES.md](PACKAGES.md) lists every package. `runtime/` and `tool/` are separate Blood workspaces. The tool never links `pgood`, so it may use Blood's `pg` client package without the name clash in 6.1. `pgsys` and `pgapi` are generated on the user's machine for each Postgres install, and never committed or shipped (R15, 01 section 9).

### 2.3 C budget

C holds no logic, and generators write all of it: wrappers for calls out, entry points for calls in, and one fixed helper that catches and raises. 02 section 2 defines the three. Nobody writes C by hand, except to bring in a third-party library.

## 3. Errors and control flow

[02](02-runtime-safety.md) specifies all of this. This section states what every other spec may rely on.

### 3.1 The two hazards

- Postgres raises `ERROR` with `siglongjmp`. Jumping over a Blood frame skips `defer`, leaks owners and leaves Blood's runtime state wrong.
- Blood traps with `_longjmp` to the nearest `@export` or `@c_fn` wrapper (`compiler/llvm/ffi/cdylib_embed.blood`). It skips `defer` and leaks what the frames owned (P1).

So neither jump may cross the other side's frames. Blood frames are always bracketed: a generated C entry point above, a generated C wrapper below.

### 3.2 Alternatives

| Option | Verdict |
|---|---|
| **A. Guard every throwing call; return errors as values.** | **Chosen.** Correct by construction, uses Blood's own `fails`, and preserves the original `ErrorData`. Costs a `sigsetjmp` per call. |
| B. Let Postgres `longjmp` over Blood frames that hold no owners. | Rejected. Blood has no way to state or check that, and export wrappers keep thread-local records that a foreign jump would bypass. |
| C. Turn a Postgres error into a Blood trap, as pgrx turns one into a panic. | Rejected. A Rust panic runs destructors; a Blood trap does not. Every caught error would leak and skip `defer`. |
| D. Run Blood on its own stack or thread and pass errors as messages. | Rejected. The backend is single-threaded, and stack-depth checks and `PG_exception_stack` assume one stack. |

A guarded call costs about 5 ns on a laptop, where a plain one costs 1 (02 section 11). Reduce it by classifying functions, not by weakening the rule. A wrapper is **guarded** unless a rule with evidence says **nothrow**, and prefer the Postgres function that does the whole job in one call (02 section 11, 01 section 7.2).

### 3.3 One error, step by step

A query calls `geo_places()`; the query inside it fails.

```text
 1  Postgres executor
 2  C   geo_places              entry point, generated
 3  B   sql_geo_places          @export: a trap from here on calls C
 4  B   geo.places              author code, defers pending
 5  C   pgsys_SPI_execute       wrapper, generated: PG_TRY armed
 6  Postgres SPI, parser ...    ereport(ERROR)
```

1. `siglongjmp` unwinds 6 to 5. Only C frames are crossed.
2. The wrapper copies the error out, clears it, restores the memory context, and returns the copy (02 section 2.2).
3. Blood leaves the copy waiting for frame 2. Frame 4 sees `fail pgood.Error`, and its `defer`s run. `?` carries the value to frame 3, which returns.
4. Frame 2 is alone. It finds an error waiting and raises it. SQLSTATE, context and source location survive (P1, A1).

**Nested callbacks.** If 6 calls a second PGOOD function, frames 2 to 6 repeat above it. The inner entry point raises to the *outer wrapper's* `PG_TRY`, which returns a value to the outer Blood frame. No jump ever crosses more than one bracket. This also holds between two PGOOD extensions in one backend (A4, RAN).

**Trap.** In frame 4, a bounds check fails. Blood jumps to frame 3's boundary, which returns zero and records a code and message. Frame 2 sees the code and raises `XX000` with the Blood file and line (02 section 4).

**FATAL and PANIC** do not return. Blood frames below are abandoned as the process exits, so Blood state must never be the only record of something that has to be cleaned up at exit.

### 3.4 After a caught error

Catching a Postgres error does not undo what the failed call left behind: locks, pins, resource owners, a half-changed relcache. Only a (sub)transaction abort does that. But a `catch` in Blood is ordinary code, and an author can write:

```blood
let n = try { pgood.Spi.get_i64(sql)? } catch { _ => 0 }
```

| Option | Verdict |
|---|---|
| Let the `catch` hide the error | Rejected. The transaction would commit on damaged state. |
| Make it a compile error | Wanted. Blood's `fails` values can always be dropped (02 section 3.4). |
| Wrap every guarded call in a subtransaction | Rejected. Costs an XID when it writes, and far too slow per call. |
| Refuse every later call | Rejected. It is a check for misuse at run time. |
| **The error waits, and is raised when the function returns** | **Chosen.** One pointer per call. |

- The example raises the original error; the 0 goes nowhere (A3, RAN).
- Later calls are not refused. They run on whatever the failure left, as after a bare `PG_CATCH` in C.
- **Releases do nothing while an error waits, and nothing is repaired.** The abort releases (02 section 2.5).

An author who means to go on says so:

```blood
let n = try { pgood.Spi.get_i64(sql)? } catch { e => { pgood.recover(e)?
    0 } }
```

`recover` drops the waiting error, except a query cancel, which comes back as the failure (R17). Undoing what the failed call did is the author's part, usually with a subtransaction, which is a generated binding like any other (02 section 5). Soft errors (`ErrorSaveContext`, 16 and later) do not wait, because Postgres promises a clean return (02 section 3.2).

### 3.5 Entry points

Every call from Postgres into Blood has a generated entry point. 02 section 2.1 has the template. It converts arguments and results by value, and after Blood returns it raises the waiting error, if there is one. It holds no other logic.

| Kind | Used for | On an error or trap |
|---|---|---|
| ordinary | SQL functions, triggers, most hooks, `_PG_init`, worker mains, transaction callbacks that may throw | raise it |
| callback | whatever Postgres forbids from throwing | `WARNING` |

02 section 8 lists which is which. Two cases run while Postgres is already handling an error, and types keep them safe, not C (02 section 8.1):

- A `finally` hook calls the rest of the chain through a wrapper, so that error waits like any other. The body gets no service that could disturb it.
- `emit_log_hook` gets no Postgres service at all. A guarded call there would empty the error stack while the message is still on it; on 15.19 that crashed the backend (V2 in [90](90-review.md#5-probes-from-this-review)).

**A trap skips every `defer`.** What an abort releases is released by the `ERROR` that follows. A subtransaction that the author had open stays open, as when C code raises an error there. 02 section 4.3 says what that does to the session.

An error Blood raises itself (`pgood.Error.new`) waits like a caught one. `trait pgood.ToError` maps an author's own error types; glue calls it for every type in a `fails` row.

### 3.6 Rules every spec must follow

- **Never pass a closure to an `extern service`.** Blood allows it, but its callback trampoline clears the record of the entry point first (`push_cb_jmp_save` in `compiler/llvm/ffi/trampoline.blood`), so a trap inside exits the process with status 101 (A5, RAN). A backend that exits that way makes the postmaster restart every session. Callbacks are exports with generated entry points.
- **Stack overflow is not a trap.** Deep recursion in a release build died with a segmentation fault (A6, RAN). Recursive author code calls the generated `check_stack_depth()?`, and generated recursive code does the same. Entry points do not check: recursion through SQL passes through Postgres's own checks (02 section 7.2).
- **Long loops call `CHECK_FOR_INTERRUPTS()?`**, a generated binding. An interrupt is an ordinary guarded error.
- **Traps are bugs, not errors.** They leak (P1: about 32 bytes for a three-element vector) and skip `defer`. No PGOOD API may trap on bad user input or a full disk.
- **No Blood threads.** The template's `caps: []` prevents them. `std.tasks` must never run in the postmaster.

## 4. Memory and lifetimes

### 4.1 Four kinds of memory

| Kind | Allocator | Freed by | Blood type |
|---|---|---|---|
| Postgres data | `palloc` | its memory context | `pgood.Text` and other anchored types |
| Blood-owned | Blood's heap | the owner going out of scope; leaked by a trap | `str`, `Vec<T>` |
| Blood arena | `std.mem.Arena` | the end of `provide` | slices, `CStr` |
| Raw | either | whoever knows | `std.ffi.Ptr<T>`, `MutPtr<T>` |

Blood has no pluggable global allocator that we found, so `Vec` and `str` never live in a memory context. They do not show in `pg_backend_memory_contexts` and do not count against any Postgres limit.

### 4.2 Alternatives for lifetimes

| Option | Verdict |
|---|---|
| A. `Copy` handles over a `Datum`, valid "until the context goes away". | Rejected as the default. Use after reset compiles. |
| B. Copy everything into Blood-owned memory. | Rejected. Fails R6. Still available as `.to_owned()`. |
| C. Closure scopes: `with_text(d) { s => ... }`. | Rejected as the base. It nests badly, and the C-callback version breaks D7. Fine as a convenience in pure Blood. |
| **D. Linear contexts and anchored values.** | **Chosen.** |

### 4.3 The model

Blood has no lifetime parameters, but its checker tracks where each view came from, a struct may hold a `view` field, a signature may say `from { cx }`, and a `linear` value must be consumed exactly once. Together these are enough:

```blood
pub linear struct Context { priv p: u64, priv parent: view Anchor }
@derive(Copy) pub struct Text { priv d: u64, priv at: view Anchor }

pub service Mem {
    fn as_str(t: Text) -> view str from { t } fails { Error };
    fn text(cx: Context, s: str) -> Text from { cx } fails { Error };
    fn reset(mut cx: Context);
    fn delete(move cx: Context);
}
```

`at` is the **anchor**. It is never read; it makes the value a borrower of whatever owns the memory. Handles are `Copy`, and copies stay anchored (01, 03 and F7, RAN). The checker then gives these results (A7, `probes/arch/lifetimes`):

| Program | Result |
|---|---|
| Use a `Text` after `delete(move cx)` | rejected, `live_view` |
| Use a `view str` after `reset(mut cx)` | rejected, `live_view` |
| Return a child-context `Text` as if it came from the parent | rejected, `live_view` |
| Put a `Text` in a `Vec`, delete the context, read the `Vec` | rejected, `live_view` |
| Forget to delete a child context | rejected, `linear_not_consumed` |
| Copy from a child into `cx`, delete the child, return the copy | accepted; correct order at run time |

The first five are compile-time results. The last also ran, against a stand-in for memory contexts that overwrites what it frees.

Contract:

1. **`cx` is explicit.** An author function that returns a handle to Postgres memory takes `cx: pgood.Context` first. One that returns a scalar, a `str` or a derived type does not need it. Glue binds it to `CurrentMemoryContext` at entry. No safe API allocates into an ambient context.
2. **Arguments are anchored to the call.** They live as long as `cx`, so a function may return an argument with `from { cx, a }`.
3. **Every borrowed Postgres type has an anchor**: varlena types, arrays, tuples, tuple descriptors, SPI results. The lender is whatever frees it: a context, an SPI connection, a slot, a relation. **An API that invalidates what it lent must write a field of the lender, or pass it `mut` or `move` to a service operation.** `mut` in the signature is not enough: Blood reads the callee's body, across packages, and if the body never writes the parameter, earlier views stay usable after the call. A service operation always counts as a write (A7, RAN: the weak form compiles and reads freed memory).
4. **Children borrow their parent.** `cx.child("name")?` returns a linear `Context`. Release it with `defer`.
5. **Switching is scoped.** `cx.enter { ... }` sets `CurrentMemoryContext` for raw calls that allocate there, and restores it with `defer`. After a trap, Postgres's abort resets it.
6. **Contexts we do not own** (`TopMemoryContext`, `CacheMemoryContext`, `fn_extra`) are lent as `view Context`, so nobody can delete them. Blood state stored across calls is a `Held<T>` (02 section 6.4), and a Postgres value is kept beside it (02 section 6.6).

**How far the checker can be trusted (A15).** About 170 programs tried to outlive a context. It refused them through locals, tuples, structs, `Option`, `Result`, enum payloads, recursive generic enums, `Vec`, `Map` (keys, values, clones, nested), `OrderedMap`, `BTreeMap`, `Box`, loops, `defer` order, callees that delete first, and closures. Two families got through, both only when the freed context has a parent, as every child context does. (An owner that borrows nothing is caught by a later check.) The five programs kept in the probe build and read freed memory when run:

| Hole in Blood 0.0.19 | Examples | Closed by |
|---|---|---|
| H1. A generic function without a `from` row returns its type parameter from more than one source, and one source is a callback. The inferred row drops that source. The same function without generics is refused. | An author's `pick<T>(f, other)`, `Vec.fold`, `Map.update_or_insert` | A `from` row that names every source; a row that leaves one out is refused |
| H2. A bulk copy of `Copy` elements drops their borrows. | `Vec.append_copy` | `append_cloned` or a loop |

`check` also accepts three close relatives: H1 with a clone in place of the callback, the result of `Map.get_or_insert_with`, and `copy_from_slice`. `build` refused the forms we ran, so they are not shown to be exploitable.

**Written again with today's runtime (AR-11, 2026-12-23, RAN on 18).** Each program makes a text in a child context and lets it out after the child is deleted:

| Program | Today |
|---|---|
| `Map.update_or_insert` | refused (`view_escapes`) |
| `Map.get_or_insert_with` | refused when the test version is compiled, which `pgood check` does |
| An author's `pick<T>(f, other)` without a `from` row | **accepted, and reads freed memory** |
| `Vec.fold` with a callback that returns the inner value | **accepted, and reads freed memory** |
| `Vec.append_copy` | **accepted, and reads freed memory**, also inside `cx.scratch` |

What one would write in their place is refused, as it should be: `pick` with `from { f, other }`, `append_cloned`, and a loop in place of `fold`. The same work with `copy_to(cx)` before the value leaves is accepted, and right. `copy_from_slice` was not run again.

**There is no lint, on purpose.** All three need a child context that the author made, a value made in it, and one of these calls. Nothing in the runtime, the examples or the templates does that. A lint works on the source and does not know the type of an element, so it would refuse `append_copy` on numbers, which is right and common. The place to close them is Blood (U12). Until then the comment of `Context.child` tells authors to copy first.

Both holes have a fix on the fork, not merged yet: [H1](https://github.com/eeeebbbbrrrr/blood/pull/13) and [H2](https://github.com/eeeebbbbrrrr/blood/pull/12). H1 was not about joining two sources: reading a local of type `T` dropped what the callback that made it had captured. So that fix covers `get_or_insert_with` too, and the one for H2 covers `copy_from_slice`. H1 with a clone in place of the callback stays open in `check`, because the rule that closes it refuses right code.

Five such programs [were accepted and read freed memory](https://github.com/eeeebbbbrrrr/pgood/tree/0493fb3abe7b674d8828195c834abd7abfedaf26/probes/arch/lifetimes) when this section was first written.

Other holes may exist. So the documentation says that the checker *catches* use after free. It does not say that it rules it out.

Two more limits:

- Raw pointers have no anchor, and an unrelated Postgres call can free memory behind a live view (`SPI_finish`, a tuple slot being cleared). Each such API follows rule 3.
- `build` refuses some correct programs that `check` accepts, with `BIR ownership rule`: an anchored value moved out by `Map.remove`, in a `Map` of `Vec`, or in a `Box` inside an enum. This is an inconvenience, not a hazard. `pgood check` therefore also compiles the test version, so that what it accepts can be built.

### 4.4 Turning an address into a view

`std.ffi.Ptr` can read a `Copy` value but offers no slice constructor. The intrinsic std uses, `rt_slice_from_parts`, is closed to user packages. What works in dev and release builds (A5b, RAN):

```blood
@derive(Copy) @repr(C) pub struct Lent { b: [u8] }

fn as_bytes(t: Text) -> [u8] {
    let s = pgood.Core.slot()          // uint64 pgood_slot[3]
    s.write_at(0, address(t)); s.write_at(1, length(t))
    std.ffi.Ptr.from_raw<Lent>(s.raw()).read().b
}
```

`pgood_slot` is a few words of C memory. Blood writes an address and a length to the first two and reads the pair back as a slice. That gives a borrowed `[u8]` over Postgres memory with no copy, and the `from` row ties it to `t`. The slot is read at once and never kept. `address` and `length` stand for the varlena macros, which are generated wrappers.

This depends on the layout of a slice inside a `@repr(C)` struct, which Blood does not document. Therefore:

- It appears in exactly one file of `pgood`, for `[u8]`, `[T]` and `view str`.
- A generated self-test runs it on every build and fails the build if the layout moved.
- An `extern service` cannot return `Ptr<Lent>` directly: `check` accepts it but `build` refuses it. Return `u64`.
- The clean fix is upstream: a public `Ptr.view(len)` (U1).

If it breaks, function arguments stay zero-copy, because an `@export` may take `[u8]` as pointer and length. Other reads fall back to one copy.

**A `view str` promises UTF-8.** Mint one only when the server encoding is UTF-8 and the bytes came from a validated type. Otherwise offer `[u8]`, or convert with a copy. 03 owns this rule.

**Pointers to structs do not need the trick.** `pgood.Ref<T>` is an address with a lender, and generated accessors load one field at a time through `Peek`:

```blood
pub struct Anchor { .. }                                             // held by whatever owns Postgres memory
@derive(Copy) pub struct Ref<T> { priv p: u64, priv at: view Anchor }
```

A `Context`, an open relation and a hook call each hold an `Anchor`. `Ref.mint` needs `std.Unsafe`. This shape ran in F7; `pgapi` is built on it (07).

## 5. Effects

### 5.1 Should Postgres capabilities be Blood services?

They have to be. `Ptr.read` needs `std.Unsafe`, a `needs` row spreads to every caller, and only a program root may provide it. A plain safe function over raw memory cannot exist: its signature would say `needs { std.Unsafe }`, and so would every author function above it. A `layer` is the only thing that can hold `std.Unsafe` and offer a service that does not mention it (A1).

What remains is granularity.

| Option | Verdict |
|---|---|
| One service, `pgood.Pg` | Rejected. Says nothing, and tests must fake all of it. |
| A few services and one bundle, `pgood.Backend` | Rejected. It was the first design. It describes neither hooks nor access methods (R11), and it hides which entries may run SQL. |
| **A small fixed core, and one generated service per Postgres header** | **Chosen.** |

```blood
// pgood: hand-written, the same in every major
pub service Mem   { .. }   // contexts, palloc, detoast, datum reads
pub service Errors { .. }  // recover, discard
pub service Log   { .. }   // messages below ERROR
pub service Peek  { .. }   // typed loads behind generated field accessors; for generated code
                           // the next version adds Spi, Storage and Ipc (05)

// pgapi: generated from the headers and the rules (07)
pub service access_table { .. }       // access/table.h
pub service utils_lsyscache { .. }    // utils/lsyscache.h
```

A signature lists what the function uses: `needs { pgood.Spi, pgapi.access_table }`. The list is usually one or two names, because helpers in the same file tend to share a header. An author who wants a shorter list declares a `bundle` of their own.

Glue provides every service that is legal at an entry, not only the ones its function names, so adding a call never changes glue. What is legal comes from the rules: `ExecutorStart` may read a table, and a transaction-abort callback may not, so `needs { pgapi.access_table }` there does not compile (F7, checked). 05 section 2.2 lists the entries. 02 to 05 may add a core service only for something the headers do not describe.

- **Raw access is its own bundle**: `pub bundle Raw = { std.Unsafe, pgood.Core, Headers, Globals }` in `pgsys` (01 section 7). A function that writes `needs { pgsys.Raw }` can do anything C can, and the word is easy to search for.
- **Settings are the author's own service.** The generator writes a layer that reads the C variables. A test provides constants instead.
- **Volatility checks.** A function that needs `Spi` but is declared `immutable` is almost certainly wrong. The generator warns. It does not infer volatility.
- **Cost.** Layers are resolved at compile time. In a release build of F7's program the body calls the C wrappers directly, with no indirect call for a layer operation (RAN, A10).

### 5.2 Raw access in full (R4)

The author declares `ffi: Ffi {}` in `package.blood` and `needs { pgsys.Raw }` on the function. Then:

| Want | Write |
|---|---|
| Call a Postgres function | `pgsys.table_open(rel, 1)?` |
| Read a struct field | `r.read().rd_refcnt` |
| Write a field | `p.write(value)`, `p.write_at(i, value)` |
| Cast | `std.ffi.Ptr.from_raw<T>(p.raw())` |
| Read a global | `pgsys.work_mem().read()` |
| Go from safe to raw | `text.datum()`, `cx.raw()` |
| Go from raw to safe | `pgood.Text.from_datum(cx, d)`: `needs { std.Unsafe }`, anchored to `cx` |

Bindgen emits each function as a Blood function over a guarded C wrapper. 01 section 5.2 shows the Blood, and 02 section 2.1 the C. The extern service is one per header. Addresses cross as `u64` and never as typed pointers: a null in a typed `Ptr` parameter or result traps (01 X4, RAN).

So raw calls get correct error handling too. What raw code gives up is lifetime and type checking, not error safety. `r.read()` copies the whole struct; for a large one, use the generated field accessors (01).

## 6. Names, versions and the build

### 6.1 Naming

| Thing | Form |
|---|---|
| Safe library | `pgood.*` |
| Generated services | `pgapi.<header>.<function>`, with C spelling kept: `pgapi.access_table.table_open` |
| Raw bindings | `pgsys.*`, with C spelling kept: `pgsys.table_open`, `pgsys.RelationData` |
| Annotations | `@pg.fn`, `@pg.type`, `@pg.only`, `@pg.test`, `@pg.guc`, ... |
| Glue package | `<ext>_glue` |
| Exported Blood body | `<ext>_body_<fn>`, hidden in the final library |
| C function Postgres loads | `<ext>_<fn>` |
| C wrappers | `pgsys_<function>`, hidden |

`pg` is only a prefix inside annotations, which never reach the compiler. As a namespace it would collide with Blood's client package `pkg/pg`, which declares `pg.Error`, `pg.Date`, `pg.Numeric` and more. Two packages may share a namespace but not a name in it: `duplicate_definition` (RAN).

Every generated file starts with `// @generated by pgood <version> from <source>; do not edit`.

### 6.2 Why projection

Blood offers no conditional compilation (P4) and no way to attach arguments to a function:

- `@pgood.Fn(immutable: true)` above a function is refused, even when the attribute belongs to a trait the function derives (RAN). It works on structs and parameters only.
- A derive cannot emit an `@export` (P3).

So something has to run before the compiler. The alternatives:

| Option | Verdict |
|---|---|
| File selection with `unloaded` | Works (P4), but only for whole files. One renamed struct field forces a copy of the function around it. |
| Annotations in comments, `//@pg.fn(...)` | Rejected. The raw tree would type-check until the first version gate, then stop. Typos would be silent. |
| Generate new source from a parsed tree | Rejected. Positions move, so every diagnostic needs a source map. |
| **Blank out what does not apply, in place** | **Chosen.** Same file name, same line, same column. |

### 6.3 Projection rules

For major `V`, `project(source, V)` yields text with the same number of lines, each the same length:

1. An `@pg.*` annotation on lines of its own becomes `//` padded with spaces. It must be a comment: a blank line would detach the `///` doc above it, and Blood rejects a detached doc (RAN). A comment between a doc and its item keeps them together (RAN).
2. An annotation inside a line, as on a parameter, becomes spaces.
3. `@pg.only(min: N)`, `(max: N)` or both apply to the next complete unit: item, field, variant, service operation, match arm, or statement, including a bare block. If `V` is outside the range, the unit and its docs are blanked too. Before `namespace`, it applies to the whole file.
4. A `///` doc that documented a blanked unit becomes `//`, since Blood rejects a detached doc.
5. An inline annotation, or an excluded unit, with non-ASCII text and code after it on the same line is refused. Blood counts columns in characters (RAN), so blanking its bytes would move them.
6. Anything else is copied byte for byte.
7. An unknown `@pg.*` name, an empty range or an unterminated unit is an error from PGOOD, at the author's position.

A8 used a small projector with rules 1 and 2 and one-line units: both versions of the example compiled, and an error in projected code reported its original line and column.

Gates are resolved on tokens, by `tool/source` (06, section 4.4). A gate cannot stand on a parameter, on an element of a list or inside an expression: gate the whole item or statement. Code whose gate includes none of the project's majors is an error.

Constants for code that differs only in values come from `pgsys.MAJOR`. It cannot select code, because the dead branch is still checked.

### 6.4 The pipeline

```text
author tree ── project(V) ──> .pgood/pg17/ws/geo/          same paths, lines, columns
                   │
                   └─ annotations ──> item model ──> geo_glue/*.blood, entries.c, schema program
tool release ── copy ───────> .pgood/pg17/ws/pgood/
binding cache ── link ──────> .pgood/pg17/ws/{pgsys,pgapi}/    generated once per install (01)
                                     │
                    blood check / blood build geo_glue --emit staticlib
                                     │
 clang entries.c pgood.c shims.c ────┴──> final link ──> geo.dylib or geo.so
                    blood run <schema program> ──> geo--1.0.sql, geo.control
                                     └──> install into that major's pkglibdir and sharedir
```

1. **Resolve** the Postgres install for `V` from `pgood.toml` and local configuration.
2. **Project** each source file.
3. **Collect** annotations into the item model: a syntactic record of each annotated item with its name, parameter and result types *as written*, docs, attributes and position. The generator copies type text into glue and never resolves names itself. It resolves aggregate and access-method *slots*, which decide the shape of glue, from the item model alone (04 section 5).
4. **Generate** glue, and one sidecar file `<ext>__pgood.blood` in the projected copy of the author's package for code that must see private items. The author's tree is untouched. Type mistakes surface when Blood checks it: glue calls helpers that `pgood` keys by argument mode, because a trait cannot declare `needs` (03 section 3). 04 must turn "no impl" in glue into an error at the author's parameter.
5. **Check and build** the glue package as a static library (P2).
6. **Generate SQL**, before the library is linked, by running a small Blood program in the same workspace that evaluates `pgood.SqlType` for the spelled types. Blood resolves the types, and nothing has to load the extension or read a section out of it. 04 owns the details and may choose otherwise with evidence.
7. **Link.** macOS: `-bundle -bundle_loader postgres`, so an unknown symbol fails the link. Linux: `-shared`, with undefined symbols checked against `postgres` by the tool, since the linker will not (ASSUMED, A11). Both export an explicit list only: module magic, `pg_finfo_*`, `_PG_init`, the SQL-callable functions, and tombstones for released functions that no longer exist (04 section 6).
8. **Install** atomically, into the scratch image that `run` and `test` use, never into the developer's real Postgres unless `pgood install` asks for it (06 section 5.4).

The export list matters because Postgres loads libraries with `RTLD_GLOBAL`, and every Blood static library exposes the same few names, among them `blood_last_trap_code` and `blood_last_trap_msg`. The rest of its runtime (`__blood_rt_*`) is already hidden in the archive (A4, RAN). With an export list, two PGOOD libraries run nested errors and traps in one backend on every major (A4). Without one, a library on Linux would read the *other* library's trap record (ASSUMED; [`two-libraries`](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/runtime/two-libraries) has the control for Linux). macOS binds each library to itself either way.

**Caching.** Rewrite a projected file only when its bytes change, and keep each major's Blood store in its own workspace. Editing one version's branch then does not disturb the others.

**Checking.** `pgood check` checks the default major; `pgood check --all` checks every major in `pgood.toml`. Our own tests use `--all`. Code excluded everywhere is an error.

**Editors.** Plain `blood lsp` rejects `@pg.*`, completes nothing, and reads all bindings again after each change. So `pgood lsp` answers itself: mistakes from `pgood check` on a copy with the unsaved text, and names from the bindings (06 section 7).

**Tests.** `test` blocks run under `blood test` with no server. `@pg.test` functions become SQL-callable functions, run in a scratch cluster and are left out of installed builds. Gates apply to both.

`pgood` itself uses `@pg.only` and the same projector. There is one mechanism for the library and for authors.

## 7. Distribution

Blood lets `std.Unsafe` be held only by std, the compiler and a **local** package that declares `ffi`. A package fetched under `.blood/pkgs` never qualifies, and no manifest can grant it (`provide_unsafe_pkg_ok` in `compiler/check/provide/policy.blood`). Both `pgood` and an author's raw code need it.

| Option | For | Against | Verdict |
|---|---|---|---|
| **Tool-managed local members** | Runs today (A1). No change to Blood. Bindings match the Postgres install exactly. The workspace is generated anyway. | `blood pkg` does not manage PGOOD. | **Default** |
| Author vendors sources into the repository | Same rule satisfied, fully offline | Thousands of generated lines in every extension; upgrades by hand | Available as `pgood vendor` |
| All raw access in C, `pgood` as an ordinary dependency | A normal `Dep` with `allow_ffi` | No view can be minted, so R6 fails. A C call per field. Glue callbacks each need naming in `allow_callbacks`. | Rejected |
| Author's tree is a member of a PGOOD checkout | Simple for us | Inverts ownership; one extension per checkout | Rejected; used for `examples/` |
| Upstream change: let a root grant `unsafe` to a dependency | The right end state | Not ours to schedule | Ask (U2) |
| Fork Blood | Full control | We would own a pre-alpha compiler | Rejected |

**This follows the rule; it does not evade it.** Blood's rule is that the owner of the checkout vouches for unsafe code by having it as local source. Running `pgood` does put PGOOD's source in the author's workspace, where it can be read, and the author chose the tool. The documentation must say plainly that installing PGOOD trusts it with raw memory, as with pgrx.

Details:

- The tool's release archive contains `runtime/` and `rules/` with a manifest of hashes. It contains no bindings. The tool copies it, marks the copies read-only and checks the hashes. An edited copy is an error unless `pgood vendor` was used.
- `package.blood` names `pgood` with no source. That means "workspace member", which is true in the generated workspace. The PGOOD version is pinned in `pgood.toml`.
- Ordinary third-party Blood packages work unchanged. They stay external and hold no `std.Unsafe`.
- **Shared PGOOD libraries**, such as a package of geometric types that uses `pgood`, cannot be ordinary external packages. Blood refuses a fetched manifest that lists the workspace's `pgood`, by name or by path (A13, RAN). A fetched package that uses `pgood` *without* listing it does compile, but that is an accident we do not rely on, and it can never hold `std.Unsafe`. This is `[[library]]`, and it comes after the first release (PLAN.md, milestone M8). `pgood.toml` lists them with a Git URL and commit; the tool projects them like the author's source and adds them as local members. `unsafe = true` is required for any that declare `ffi`.

If U2 lands, `pgood` becomes an ordinary dependency. Projection, glue and the generated workspace stay.

## 8. Blood version policy

Blood promises no compatibility before 1.0, and PGOOD relies on details it does not document. So:

1. **One PGOOD release, one Blood version.** No ranges. The generated `workspace.blood` sets `toolchain: "0.0.19"`, a field Blood already supports (`pkg_toolchain_field` in `compiler/drive_core/workspace/manifest/parse.blood`). The tool installs that toolchain in its own directory and never uses whatever `blood` is on `PATH`.
2. **Extensions do not choose the Blood version.** They choose a PGOOD version.
3. **Our own tests are the conformance suite**: `blood test` in `tool/`, and `pgood test` for the runtime, the bindings and the examples. An upgrade is a pull request that changes the pin and passes them on each supported OS and major, in dev and release, before any framework code is touched.
   Until a release has `--host-trap` (02 section 2.3), the pin is a commit of a fork, in [`tool/blood/pin`](../../tool/blood/pin). [How to build it](../../tool/blood/README.md).
4. **Undocumented dependencies are listed**, each with a probe and a fallback:

| Dependency | Probe | If it breaks |
|---|---|---|
| Slice layout in a `@repr(C)` struct | A5b | argument views, else one copy |
| `--host-trap`: the runtime unwinds its records and calls `blood_host_trap`, which may enter Blood again and leaves by a jump | P1, A3, RUNTIME-P15, P20, AR-12 | no release on that Blood version |
| `allow_ffi` reachability from the root | A2 | change generated manifests |
| Anchor fields and `from` rows reject escapes | A7, A15 | document the hole in 4.3; add closure scopes |
| `caps: []` holds at glue roots | A9 | drop the claim |

5. **Negative probes count.** A7's rejected programs must stay rejected. An upgrade that accepts one has weakened PGOOD's safety and blocks the release.
6. **Cadence.** Try each Blood release; adopt one only when it brings a fix or feature we want.
7. **Bugs in Blood are filed and fixed in the maintainer's fork**, [github.com/eeeebbbbrrrr/blood](https://github.com/eeeebbbbrrrr/blood), with the probe as the reproduction. Never file anything with the Blood project itself. Workarounds name the issue and the condition for removing them.

Wanted in Blood, in order. U3, U5 and U12 are filed, in the fork only. The others are wishes:

| ID | Change | Removes |
|---|---|---|
| U1 | `Ptr.view(len)` under `std.Unsafe` | the `Lent` layout trick |
| U2 | A root grant of `std.Unsafe` to a named dependency | tool-managed copies |
| U3 | Contain traps in closures passed to C; [filed](https://github.com/eeeebbbbrrrr/blood/issues/1) | D7 |
| U4 | Attributes with arguments on functions | most annotation blanking |
| U5 | Stack-overflow trap in library builds; [filed](https://github.com/eeeebbbbrrrr/blood/issues/2) | manual recursion checks |
| U6 | `MutPtr.view_mut(len)` | positional writes (03) |
| U7 | Atomics at an address | the shared-memory wrappers (05) |
| U9 | Generic service operations | per-type helpers (05) |
| U10 | `split` over a `view str` | hand-written scanning in parsers (03) |
| U12 | Inferred `from` rows of generic functions include callbacks (and clones); bulk copies keep their elements' borrows (4.3, H1 and H2). This is a soundness bug, so it comes first; [filed on the fork](https://github.com/eeeebbbbrrrr/blood/issues/3) | the lint in 4.3 |
| U11 | Diagnostics as structured data; server error fields from the `pg` client | parsing text (06) |

U8, freeing a box whose guard trapped, is withdrawn: 02 no longer uses that box.

None is required for the plan.

## 9. What each spec inherits

| Spec | Must use | Decides |
|---|---|---|
| 01 bindgen | `pgsys` names, `bundle Raw`, guarded by default, wrappers that return NULL or the caught error, one output per install | reading headers, layouts, bitfields, wrapper classes, the cache |
| 02 errors and memory | no logic in C, errors that wait until Blood returns, `Context`, anchors | the fields of `Error`, soft errors, no-throw callbacks, long-lived contexts |
| 03 types | anchors, the single view-minting file, `from { cx }` results, the UTF-8 rule | copy costs per type, detoast, builders, expanded objects |
| 04 functions and schema | `@pg.*` syntax, item model with types as written, glue as the only export site | attribute list, `SqlType`, SQL ordering, upgrade SQL |
| 05 server APIs | the standard wrapper for every entry, no closures to C, lenders for SPI and slots | SPI, SRFs, GUCs, triggers, hooks, workers |
| 06 tooling | `.pgood/pg<V>/ws`, projection rules, pinned toolchain, export list | commands, configuration, cluster management, language server, packaging |
| 07 rules and `pgapi` | the shapes `pgood` defines (`Context`, `Anchor`, `Error`), wrapper classes | rule format, verdicts, analysis, generated services, hooks, callback tables |

## 10. Test strategy for the architecture

- **Boundary suite** on every major and OS: error, trap, nested error, nested trap, swallowed error, two libraries. Checks SQLSTATE, `CurrentMemoryContext`, and that the same backend still answers.
- **Assert-enabled Postgres** in our tests, so leaked pins, locks and wrong resource owners fail loudly.
- **Leak runs**: 300,000 caught errors must not grow backend memory. Trap growth is recorded, not asserted to be zero.
- **Rejection suite**: programs that must not compile, with the expected code (section 8, rule 5).
- **Projection properties**: for generated sources and every major, line count and line lengths are unchanged, projecting twice changes nothing, and text outside annotations and excluded units is identical. **Done**: [`projection_tests.blood`](../../tool/source/src/projection_tests.blood), with Blood's `verify`.- **Export audit**: the final library exports the list and nothing else.

## 11. Probes

Done, on macOS arm64, in dev and release where the mode can matter, on all five majors where a server is involved. Each links to its program, in the last commit that had it.

| ID | Question | Result | Probe |
|---|---|---|---|
| A1 | Do the four packages, layers over `std.Unsafe`, borrowed text arguments (inline and compressed), palloc results, child contexts, subtransactions and nested SPI work in a server? | RAN: yes. 20,000 caught errors left no stray contexts. | `workspace`, `boundary` |
| A2 | Who may hold `std.Unsafe`? | RAN (checked): `pgood`, if one unbroken chain of `allow_ffi` edges reaches it from the root. An author package without `ffi` is refused `pgsys.Raw` and accepted for a service without `std.Unsafe`. | `arch/authority` |
| A3 | Does an error that waits work? | RAN: yes. An error that Blood swallows is still raised. AR-12 checks it in every state. | `workspace`, [`traps`](https://github.com/eeeebbbbrrrr/pgood/tree/7059b96316ba5693135105c230ae15ccf6b9c20c/probes/runtime/traps), the model in [`runtime/tests`](../../runtime/tests/) |
| A4 | Can two libraries share a backend? | RAN on macOS and Linux x86-64: yes, with errors and traps nested three deep, both ways, 4,000 times. On Linux without an export list the second library calls into the first. | `runtime/two-libraries` |
| A5 | What does a trap in a callback do? | RAN: a closure passed to C exits the process with 101. A named `@c_fn` is contained. | `arch/callback-traps` |
| A5b | Can a borrowed slice be made from an address? | RAN: yes, through `Ptr<Lent>`. | `arch/borrowed-slice` |
| A6 | What does deep recursion do? | RAN: segmentation fault, in dev as well as release. | `arch/callback-traps` |
| A7 | Does the checker enforce context lifetimes? | RAN: yes, for the programs in 4.3, unless a `mut` callee writes nothing. | `arch/lifetimes` |
| A8 | Does the section 1 example compile for two majors after projection? | RAN: yes, against stubs. The probe takes the example from this document. | `arch/example`, `codegen/projection` |
| A9 | Does `caps: []` block host access? | RAN (checked): neither glue nor the author's package can provide `Fs`, and the author cannot ask for more than glue has. | `arch/authority` |
| A10 | Are layer calls inlined in release builds? | RAN, by disassembly of F7: direct calls to the C wrappers. Dev builds do not inline them. | `pgapi-shape` |
| A12 | Does `blood lsp` serve a generated workspace from unsaved text? | RAN: yes, at identical positions, but with no completion, and with the real bindings 6 to 9 s and 2 to 3 GB for an edit. So `pgood lsp` does not use it (06 section 7). | `tooling/lsp` |
| A13 | Can an external package depend on a workspace member? | RAN: no. It can use one it does not list, which section 7 does not rely on. | `arch/authority` |
| A14 | Does Blood's runtime survive `fork` from a preloading postmaster? | RAN: yes (02, 05). Linux belongs to AR-2. | [`runtime/tests`](../../runtime/tests/) |
| A15 | Are anchors sound through `Map` and enum payloads? | RAN: yes for the holders. No through some generic functions and bulk copies: 4.3 lists the holes. | `arch/lifetimes` |
| A16 | Can a layer in the glue package implement the author's `Settings` and be replaced in a test? | RAN: yes, from a test in either package. | `arch/example` |

Sections 2.1, 5.2 and 6.1 also rely on two packages sharing a namespace; `shared-namespace` in `arch` checks it.

Open:

| ID | Question | Smallest program | Expected | Fallback |
|---|---|---|---|---|
| A11 | Do the static library, export list and symbol check work on Linux x86-64 and arm64, glibc? | A1 and A4 there | same results | a version script plus `objcopy --localize-hidden` |

## 12. Risks

| Risk | Response |
|---|---|
| A Blood release breaks the boundary | Pinned version, conformance suite, slow adoption |
| The ownership checker has holes, so anchors overpromise. Two are known and read freed memory (4.3) | Lint for the known ones; rejection suite; describe anchors as "catches", not "guarantees"; U12 |
| Trap leaks accumulate in pooled backends | No traps on user input; every trap is an ERROR in the server log; documentation |
| A wrongly listed nothrow function throws | The list is 12 names in `rules/core.txt`; when unsure, guard |
| Generated workspaces are large | Bindings are cached per install and linked in. Blood's own store is not shared: 127 MB for one major with all of `pgapi` (F8). 06 measures it and `pgood clean` removes it |
| x86-64 builds use AVX2 by default and fail on older machines | The release and package profiles set a baseline CPU explicitly (06 section 12) |
| Projection confuses authors | `pgood expand --pg 17` prints it; positions never move |

## 13. Work items

| ID | Work | Depends on | Accepted when |
|---|---|---|---|
| AR-1 | Move A1 to A9 into `probes/` with one runner | none | **Done.** `probes/run` reproduced every RAN claim in section 11, with its controls. Most of those probes are deleted since; section 11 links to them |
| AR-2 | Run P1, P2 and A1 to A9 on Linux x86-64 and arm64, majors 15 to 19 | AR-1 | results recorded; A11 closed. **Done**: all suites pass on both, on 15 to 19 |
| AR-3 | Close A13, A15 and A16 | AR-1 | **Done.** A13 and A16 have results; A15 found the holes in 4.3 |
| AR-11 | The five programs of 4.3 | TOOLING-5 | **closed without a lint**: two are refused by now, three are not and are told to authors (4.3) |
| AR-9 | Rejection suite | RUNTIME-W5 | **done** for what a signature can say: the 4.3 table is [`misuse`](../../tool/testing/live/misuse/), and 07 section 6 says which of its rows are refused, and where. The other rows would need special knowledge of a subsystem, which the requirements exclude |
| AR-10 | File the wanted changes of section 8 in the maintainer's fork of Blood, never with the Blood project, each with a reproduction | AR-1 | **dropped**: the three that matter are filed (U3, U5, U12), and the plan needs none of the others |
| AR-12 | Models with Blood's `verify` package for crossing between C and Blood with nested calls, errors and traps; tests for server instances, ports and shared builds in the tool | RUNTIME-W2 | **done**: crossing by a model that the real code follows step by step (02 section 2.4, [`runtime/tests`](../../runtime/tests/)); the tool by live tests with two checkouts, a killed server and a stolen port, not by models |

Four items moved to the spec that owns the work, so that each has one owner: AR-4 is RUNTIME-W2, AR-5 is TOOLING-5, AR-6 is RUNTIME-W4 to W6, AR-7 is TOOLING-6 and AR-8 is TOOLING-7.
