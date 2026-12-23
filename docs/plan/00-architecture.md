# 00. Architecture contract

This document settles what the subsystem specs share: package boundaries, the error model, lifetimes, effects, versioning, the build pipeline, distribution and toolchain pinning. Specs 01 and up own their interiors. If a spec needs to break a rule here, change the rule here first.

**Evidence.** Blood 0.0.19; compiler and std source cited at commit `ffbc467`; pgrx 0.20.1. Paths are relative to those repositories.

- **RAN**: compiled, and executed unless the text says "checked". macOS arm64, and Linux x86-64 where a probe in `probes/` covers it.
- **VERIFIED**: read in source, at the symbol cited.
- **ASSUMED**: neither. Each has a probe in [section 11](#11-probes).

`P1` to `P6` and `F1` to `F10` refer to [PROBES.md](PROBES.md). `A1` and up are this document's probes.

## 0. Decisions at a glance

| # | Decision | Section |
|---|---|---|
| D1 | Five Blood packages per build: `pgsys` (raw, generated), `pgood` (core, hand-written), `pgapi` (generated services over Postgres's own APIs), the author's, and generated glue. | 2 |
| D2 | The build runs in a generated workspace, one per Postgres major. Blood never compiles the author's tree directly. | 6 |
| D3 | `@pg.*` annotations are PGOOD's, not Blood's. A position-preserving projection removes them, so diagnostics need only a path change. | 6 |
| D4 | Every C-to-Blood entry has a C wrapper with a `PgoodFrame`. Every Blood-to-Postgres call that can throw goes through a guarded C shim. | 3 |
| D14 | No logic in C, no runtime checks for misuse, and no repair of Postgres's state after an error ([REQUIREMENTS.md](REQUIREMENTS.md)). D4 to D6 and D13 predate this. | 2.3, 3 |
| D5 | A Postgres error caught outside a subtransaction **aborts the frame**: later calls fail with the same error, and swallowing it does not work. | 3.4 |
| D6 | The wrapper, not Blood, rolls back subtransactions left open by a trap. | 3.5 |
| D7 | No Blood closure is ever passed to C. A trap inside one ends the backend. | 3.6 |
| D8 | Memory contexts are `linear` values. Postgres data carries a view of its context, and Blood's checker rejects use after reset or delete. | 4 |
| D9 | Postgres capabilities are Blood services, named one by one in a signature. There is no catch-all bundle. `std.Unsafe` stops at PGOOD's layers. | 5 |
| D10 | `pgood`, the C runtime and the rules ship as source with the tool. `pgsys` and `pgapi` are generated for each Postgres install and cached. All become local members of the generated workspace. | 7 |
| D11 | Each PGOOD release pins exactly one Blood version. | 8 |
| D12 | Library namespaces are `pgood`, `pgapi` and `pgsys`, never `pg`, which Blood's own Postgres client uses. | 6.1 |
| D13 | Code that runs while Postgres is already handling an error gets its own wrapper class. It may not touch the error in flight. | 3.5 |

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
    pgood       hand-written core: errors, contexts, datums, SPI
      |
    pgsys       generated per install: types, constants, guarded calls
```

Each package may use any package below it, not only the next one.

| Package | Written by | `ffi` | May hold `std.Unsafe` | Contents |
|---|---|---|---|---|
| `pgsys` | bindgen (01) | yes | yes | `@repr(C)` types, constants, one `extern service` per header, guarded wrappers, `bundle Raw`, C shims |
| `pgood` | hand (02, 03, 05) | yes | in layers | `Context`, varlena types, `Error`, conversions, SPI, transactions, settings, workers, shared memory |
| `pgapi` | bindgen from `rules/` (07) | yes | in layers | one service per header, owned handles, borrowed references, hooks, callback tables |
| author's | author | optional | only with `ffi` | the extension |
| `<ext>_glue` | generator (04) | yes | yes, at roots | one `@export` per entry, plus the C wrappers beside it |

The structure without `pgapi` was compiled, linked and run inside Postgres 16.15 and 18.6 (A1). The generated `pgapi` shape was compiled, linked and run against C stubs (F7), and the whole of 18.6 in that shape type-checks (F8). A package needs its own `ffi` declaration for its layers to hold `std.Unsafe`, so `pgapi` has one (F8).

Rules:

1. Dependencies point down only, so `pgood` cannot use `pgapi`. What the core needs from Postgres it calls through `pgsys`. `pgsys` wrappers need the error type, so the `pgsys` *package* declares `pgood.Error` and its constructors in `namespace pgood`. A Blood package may declare names in another namespace, and A1 ran this way. The type has one name everywhere, and Blood has no plain type aliases to give it a second (`type X = Y` needs a `where` rule; RAN).
2. Only the glue package contains `@export`, apart from one drop function per library that 02 section 6.4 puts in glue as well. Only glue writes `provide { std.Unsafe }`.
3. Glue is the only root with `ffi`. The schema program (`<ext>_schema`, 04) is a second root and has none. Blood grants `ffi` only along `allow_ffi` edges from a root, and a root is a member nobody depends on.
4. The author may add `extern service`s and C sources for a third-party library under the author's own `ffi`. Postgres symbols go through `pgsys`.

**An honest limit.** "No `ffi`" proves the package never dereferences a raw pointer. It does not prove that it makes no raw calls: a package without `ffi` can still name one of `pgsys`'s extern services and call it with a bad integer (A2, checked). `pgood check` therefore rejects any of them outside `pgsys`, `pgood`, `pgapi` and glue. There is one per header, so the lint reads the list the generator writes. That is a lint, not a language guarantee.

### 2.2 Repository

```text
  runtime/      pgood/ and c/ (frame.h, frame.c): the hand-written part of every extension
  rules/        what the headers do not say, with evidence (07)
  tool/         the pgood command
  examples/     each a real extension, each in CI
  probes/       the conformance suite (section 8)
  docs/plan/
```

[PACKAGES.md](PACKAGES.md) lists every package. `runtime/` and `tool/` are separate Blood workspaces. The tool never links `pgood`, so it may use Blood's `pg` client package without the name clash in 6.1. `pgsys` and `pgapi` are generated on the user's machine for each Postgres install, and never committed or shipped (R15, 01 section 9).

### 2.3 C budget

C holds no logic. It is:

- One small helper, tens of lines: copy a caught error out, clear it, restore the memory context and holdoff counts, return a status.
- Generated wrappers for calls out: one per guarded Postgres function or macro, all the same.
- Generated entry points: `PG_FUNCTION_INFO_V1` and the fmgr function, hook and callback entries, GUC variables, module magic, `_PG_init`.

## 3. Errors and control flow

> **Being redesigned.** This section still puts frames, the abort mark, saved errors and subtransaction rollback in C. They move to Blood or go away, and nothing is released between a caught error and Postgres's abort. **What does not change:** no jump crosses a Blood frame, a trap becomes an `ERROR`, a caught error is raised again unless a subtransaction rolled it back, and a cancel is never swallowed. The new form is written here once its probes pass (02).

### 3.1 The two hazards

- Postgres raises `ERROR` with `siglongjmp`. Jumping over a Blood frame skips `defer`, leaks owners and leaves Blood's runtime state wrong.
- Blood traps with `_longjmp` to the nearest `@export` or `@c_fn` wrapper (`compiler/llvm/ffi/cdylib_embed.blood`). It skips `defer` and leaks what the frames owned (P1).

So neither jump may cross the other side's frames. Blood frames are always bracketed: a C wrapper above, a guarded shim below.

### 3.2 Alternatives

| Option | Verdict |
|---|---|
| **A. Guard every throwing call; return errors as values.** | **Chosen.** Correct by construction, uses Blood's own `fails`, and preserves the original `ErrorData`. Costs a `sigsetjmp` per call. |
| B. Let Postgres `longjmp` over Blood frames that hold no owners. | Rejected. Blood has no way to state or check that, and export wrappers keep thread-local records that a foreign jump would bypass. |
| C. Turn a Postgres error into a Blood trap, as pgrx turns one into a panic. | Rejected. A Rust panic runs destructors; a Blood trap does not. Every caught error would leak and skip `defer`. |
| D. Run Blood on its own stack or thread and pass errors as messages. | Rejected. The backend is single-threaded, and stack-depth checks and `PG_exception_stack` assume one stack. |

Measured cost of A in P1: about 35 ns per call over the built-in `int4pl` for two wrappers and one guard (one laptop run). Reduce it by classifying functions, not by weakening the rule:

- **guarded**: the default for every bound function.
- **nothrow**: a reviewed allowlist that cannot reach `ereport(ERROR)`, called without `PG_TRY`. For example `MemoryContextSwitchTo` and the varlena header macros. Each entry records the reason and the majors it was checked on (01).
- **batched**: a shim that does many operations inside one guard, such as deforming a tuple.

### 3.3 Frames, step by step

A query calls `geo_places()`; the query inside it fails.

```text
 1  Postgres executor
 2  C   geo_places              wrapper: frame pushed
 3  B   geo_body_places         @export: Blood's trap boundary armed
 4  B   geo.places              author code, defers pending
 5  C   pgsys_spi_execute       guarded shim: PG_TRY armed
 6  Postgres SPI, parser ...    ereport(ERROR)
```

1. `siglongjmp` unwinds 6 to 5. Only C frames are crossed.
2. The shim copies the `ErrorData` into the frame's error context under a guard of its own, because the copy can fail; calls `FlushErrorState`; restores `CurrentMemoryContext` and the interrupt holdoff counts that `errfinish` zeroed; marks the frame aborted and returns 1 (02 section 2.4).
3. Frame 4 sees `fail pgood.Error`. Its `defer`s run. `?` carries the value to frame 3.
4. Frame 3 catches it, returns 1, and its trap boundary is disarmed.
5. Frame 2 is alone. It pops the frame and calls `ReThrowError`. SQLSTATE, context and source location survive (P1, A1).

**Nested callbacks.** If 6 calls a second PGOOD function, frames 2 to 6 repeat above it. The inner wrapper rethrows to the *outer shim's* `PG_TRY`, which returns a value to the outer Blood frame. No jump ever crosses more than one bracket. This also holds between two PGOOD extensions in one backend (A4, RAN).

**Trap.** In frame 4, a bounds check fails. Blood jumps to frame 3's boundary, which returns zero and records a code and message. Frame 2 must check `blood_last_trap_code()` on every return, before it looks at the result, and copy the message before anything else can run Blood code. It then raises `XX000` with the Blood file and line.

**FATAL and PANIC** do not return. Blood frames below are abandoned as the process exits, so Blood state must never be the only record of something that has to be cleaned up at exit.

### 3.4 Aborted frames

Catching a Postgres error does not undo what the failed call left behind: locks, pins, resource owners, a half-changed relcache. Postgres only guarantees that after a (sub)transaction abort. But a `catch` in Blood is ordinary code, and nothing would stop an author from writing:

```blood
let n = try { pgood.Spi.get_i64(sql)? } catch { _ => 0 }
```

| Option | Verdict |
|---|---|
| Document it as unsafe | Rejected. It reads as normal Blood. |
| Wrap every guarded call in a subtransaction | Rejected. Costs an XID when it writes, and far too slow per call. |
| **Abort the frame** | **Chosen.** The same rule users know from a failed transaction block. |

When a shim catches an error it sets `frame->aborted` to the current transaction nest level. Outside a transaction that level is 0, so the frame stores -1 for "not aborted". From then on:

- Every guarded shim returns the failure at once without calling Postgres.
- Nothrow shims still work, so `defer`s can switch contexts and delete them.
- Rolling back a subtransaction at or below that level clears the mark, unless the error is a query cancel or an assertion failure. PL/pgSQL excludes the same two from `WHEN OTHERS`. Otherwise a loop that recovers from bad rows would ignore Ctrl-C (F3; 02 section 5.1).
- If Blood returns success while the mark is set, the wrapper raises the saved error anyway.

A3 ran this on 18.6: swallowing `1/0` still raises `22012`; the same query inside `pgood.subxact` is recovered.

The supported way to recover:

```blood
let n = try { pgood.subxact() { pgood.Spi.get_i64(sql)? }? } catch { _ => 0 }
```

`subxact` is a Blood function that takes a closure and calls it from Blood, with begin, commit and abort as separate shims. The closure never reaches C, so D7 holds (A1). Soft errors (`ErrorSaveContext`, 16 and later) do not abort the frame, because Postgres promises a clean return; 02 owns that path and the fallback for 15.

### 3.5 The wrapper

The C wrapper keeps a `PgoodFrame` on its own stack: the entry context, resource owner and nest level, the saved errors, and the abort mark. 02 section 2.2 owns the struct.

`pgood_leave(frame, rc)` runs with no Blood frame live, in this order:

1. Read the trap code. If set, copy the message into `entry_cxt`.
2. Pop the frame and switch to `entry_cxt`. A trap skips the `defer` that would have switched back.
3. On a trap, an error or an aborted frame: while the nest level is above the one at entry, call `RollbackAndReleaseCurrentSubTransaction`, even if the procedure committed in between; then restore the context, and restore `CurrentResourceOwner` if the transaction is still the one we entered in (F4).
4. Trap: `ereport(ERROR)`. Otherwise error or aborted: `ReThrowError`, or a new `ereport` for an error Blood raised.
5. Success: delete `error_cxt` if it exists.

**Step 3 is not optional.** A trap inside `pgood.subxact` leaves the subtransaction open. PL/pgSQL's exception handler then rolls back *ours* instead of its own. With step 3 removed, the server crashed on the statement after a three-iteration PL/pgSQL loop. With it, the same script passed, and so did 2,000 iterations (A3).

The error copy goes in `error_cxt`, not the current context, because the current context may be a child that a `defer` deletes while the error is still propagating.

There are three wrapper classes. 02 section 2 defines each.

| Class | Used for | On an error |
|---|---|---|
| normal | SQL functions, triggers, most hooks, `_PG_init`, worker mains, transaction, relcache and exit callbacks that may throw | rethrow |
| no-throw | callbacks Postgres forbids from throwing | report at `WARNING` |
| error in flight | `finally` hooks, `emit_log_hook` | the original error always wins |

The third exists because `FlushErrorState` empties the whole error stack. A normal wrapper that caught an error of its own there would destroy the error Postgres was already handling, and on 15.19 it crashed the backend (V1, V2 in [90](90-review.md#5-probes-from-this-review); the fix ran as F1 and F2).

An error Blood raises itself (`pgood.Error.new`) crosses as SQLSTATE plus text. Glue copies those into `error_cxt` before returning. `trait pgood.ToError` maps an author's own error types; glue calls it for every type in a `fails` row.

### 3.6 Rules every spec must follow

- **Never pass a closure to an `extern service`.** Blood allows it, but its callback trampoline clears the trap boundary first (`push_cb_jmp_save` in `compiler/llvm/ffi/trampoline.blood`), so a trap inside exits the process with status 101 (A5, RAN). A backend that exits that way makes the postmaster restart every session. Use a named `@c_fn` with its own C wrapper; its trap stays contained (A5, RAN).
- **Stack overflow is not a trap.** Deep recursion in a release build died with a segmentation fault (A6, RAN). Wrappers call `check_stack_depth()` before entering Blood. Recursive author code calls `pgood.check_stack()?`. Generated recursive code must do the same.
- **Long loops call `pgood.check_interrupts()?`.** An interrupt is an ordinary guarded error.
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
5. **Switching is scoped.** `cx.enter { ... }` sets `CurrentMemoryContext` for raw calls that allocate there, and restores it with `defer`. The wrapper restores it after a trap.
6. **Contexts we do not own** (`TopMemoryContext`, `CacheMemoryContext`, `fn_extra`) are lent as `view Context`, so nobody can delete them. Values stored across calls use `Kept<T>` or `Held<T>` (02 section 6).

**How far the checker can be trusted (A15).** About 170 programs tried to outlive a context. It refused them through locals, tuples, structs, `Option`, `Result`, enum payloads, recursive generic enums, `Vec`, `Map` (keys, values, clones, nested), `OrderedMap`, `BTreeMap`, `Box`, loops, `defer` order, callees that delete first, and closures. Two families got through, both only when the freed context has a parent, as every child context does. (An owner that borrows nothing is caught by a later check.) The five programs kept in the probe build and read freed memory when run:

| Hole in Blood 0.0.19 | Examples | Closed by |
|---|---|---|
| H1. A generic function without a `from` row returns its type parameter from more than one source, and one source is a callback. The inferred row drops that source. The same function without generics is refused. | An author's `pick<T>(f, other)`, `Vec.fold`, `Map.update_or_insert` | A `from` row that names every source; a row that leaves one out is refused |
| H2. A bulk copy of `Copy` elements drops their borrows. | `Vec.append_copy` | `append_cloned` or a loop |

`check` also accepts three close relatives: H1 with a clone in place of the callback, the result of `Map.get_or_insert_with`, and `copy_from_slice`. `build` refused the forms we ran, so they are not shown to be exploitable, but the lint covers them.

The holders asked about are sound, so the fallback is a narrow lint, not a ban on holders. `pgood check` will:

1. refuse a generic function in the author's package or in `pgood` whose result mentions a type parameter that two or more of its parameters also mention, callbacks included, unless it has a `from` row that names them all;
2. refuse `fold`, `update_or_insert`, the result of `get_or_insert_with`, `append_copy` and `copy_from_slice` when the element is an anchored type or a view.

`probes/arch/lifetimes` keeps five such programs and expects each to be accepted and to read freed memory. When Blood fixes one (U12), that check fails, and its part of the lint can go.

The lint does not see types it cannot name, such as an inferred element type, and other holes may exist. So the documentation says that the checker *catches* use after free. It does not say that it rules it out.

Two more limits:

- Raw pointers have no anchor, and an unrelated Postgres call can free memory behind a live view (`SPI_finish`, a tuple slot being cleared). Each such API follows rule 3.
- `build` refuses some correct programs that `check` accepts, with `BIR ownership rule`: an anchored value moved out by `Map.remove`, in a `Map` of `Vec`, or in a `Box` inside an enum. This is an inconvenience, not a hazard. `pgood check` therefore cannot promise that a build succeeds.

### 4.4 Turning an address into a view

`std.ffi.Ptr` can read a `Copy` value but offers no slice constructor. The intrinsic std uses, `rt_slice_from_parts`, is closed to user packages. What works in dev and release builds (A5b, RAN):

```blood
@derive(Copy) @repr(C) pub struct Lent { b: [u8] }

fn as_bytes(t: Text) -> [u8] {
    std.ffi.Ptr.from_raw<Lent>(pgsys.Shim.slice_of(t.d)).read().b
}
```

The shim returns the address of a `{ const void *p; uint64 n; }`. `Shim` here stands for the generated extern service that holds the shim. Reading the pair as a slice gives a borrowed `[u8]` over Postgres memory with no copy, and the `from` row ties it to `t`.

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
pub service Spi   { .. }   // queries
pub service Xact  { .. }   // subtransactions, snapshots
pub service Log   { .. }   // ereport below ERROR
pub service Proc  { .. }   // interrupts, stack depth, identity
pub service Peek  { .. }   // typed loads behind generated field accessors; for generated code
pub service Storage { .. } // slot writing, page locks and views, row writes (05)
pub service Ipc   { .. }   // declared locks, atomics, conditions (05)

// pgapi: generated from the headers and the rules (07)
pub service access_table { .. }       // access/table.h
pub service utils_lsyscache { .. }    // utils/lsyscache.h
```

A signature lists what the function uses: `needs { pgood.Spi, pgapi.access_table }`. The list is usually one or two names, because helpers in the same file tend to share a header. An author who wants a shorter list declares a `bundle` of their own.

Glue provides every service that is legal at an entry, not only the ones its function names, so adding a call never changes glue. What is legal comes from the rules: `ExecutorStart` may read a table, and a transaction-abort callback may not, so `needs { pgapi.access_table }` there does not compile (F7, checked). 05 section 2.2 lists the entries. 02 to 05 may add a core service only for something the headers do not describe.

- **Raw access is its own bundle**: `pub bundle Raw = { std.Unsafe, Shim, Headers, Globals }` in `pgsys` (01 section 7). A function that writes `needs { pgsys.Raw }` can do anything C can, and the word is easy to search for.
- **Settings are the author's own service.** The generator writes a layer that reads the C variables. A test provides constants instead.
- **Volatility checks.** A function that needs `Spi` but is declared `immutable` is almost certainly wrong. The generator warns. It does not infer volatility.
- **Cost.** Layers are resolved at compile time. In a release build of F7's program the body calls the C shims directly, with no indirect call for a layer operation (RAN, A10).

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

Bindgen emits each function as a Blood wrapper over a guarded shim. This is the shape that ran in A1:

```blood
pub fn palloc(cxt: u64, n: u64) -> std.ffi.MutPtr<u8> needs { Raw } fails { Error } {
    let p: u64 = 0
    if Shim.palloc(cxt, n, mut p) != 0 { fail Error.caught() }
    std.ffi.MutPtr.from_raw(p)
}
```

In `pgsys` the extern service is one per header. Addresses cross as `u64` and never as typed pointers: a null in a typed `Ptr` parameter or result traps (01 X4, RAN).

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
| Shims | `pgsys_<function>`, hidden |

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

1. An `@pg.*` annotation on lines of its own becomes `//` padded with spaces. It must be a comment: a blank line would detach the `///` doc above it, and Blood rejects a detached doc (RAN).
2. An annotation inside a line, as on a parameter, becomes spaces.
3. `@pg.only(min: N)`, `(max: N)` or both apply to the next complete unit: item, field, variant, service operation, match arm, or statement, including a bare block. If `V` is outside the range, the unit and its docs are blanked too. Before `namespace`, it applies to the whole file.
4. A `///` doc that documented a blanked unit becomes `//`, since Blood rejects a detached doc.
5. An inline annotation with non-ASCII text and code after it on the same line is refused. Blanking it would move the columns.
6. Anything else is copied byte for byte.
7. An unknown `@pg.*` name, an empty range or an unterminated unit is an error from PGOOD, at the author's position.

A8 used a small projector with rules 1 and 2 and one-line units: both versions of the example compiled, and an error in projected code reported its original line and column.

Gates are resolved on tokens, so the projector needs a lexer and bracket matching. It uses Blood's own (`tool/source`, 06 section 4.4).

Constants for code that differs only in values come from `pgsys.MAJOR`. It cannot select code, because the dead branch is still checked.

### 6.4 The pipeline

```text
author tree ── project(V) ──> .pgood/pg17/ws/geo/          same paths, lines, columns
                   │
                   └─ annotations ──> item model ──> geo_glue/*.blood, wrappers.c, schema program
tool release ── copy ───────> .pgood/pg17/ws/pgood/
binding cache ── link ──────> .pgood/pg17/ws/{pgsys,pgapi}/    generated once per install (01)
                                     │
                    blood check / blood build geo_glue --emit staticlib
                                     │
 clang wrappers.c frame.c shims.c ───┴──> final link ──> geo.dylib or geo.so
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

The export list matters because Postgres loads libraries with `RTLD_GLOBAL`, and every Blood static library exposes the same few names, among them `blood_last_trap_code` and `blood_last_trap_msg`. The rest of its runtime (`__blood_rt_*`) is already hidden in the archive (A4, RAN). With an export list, two PGOOD libraries run nested errors and traps in one backend on every major (A4). Without one, a library on Linux would read the *other* library's trap record (ASSUMED; `probes/arch/two-libraries` has the control for Linux). macOS binds each library to itself either way.

**Caching.** Rewrite a projected file only when its bytes change, and keep each major's Blood store in its own workspace. Editing one version's branch then does not disturb the others.

**Checking.** `pgood check` checks the default major; `pgood check --all` checks every major in `pgood.toml`. CI uses `--all`. Code excluded everywhere is an error.

**Editors.** Plain `blood lsp` rejects `@pg.*`, so `pgood lsp` sits in front. It holds the author's buffers, projects them for the selected major, forwards the text and rewrites only file URIs. Positions pass through unchanged. It serves diagnostics, hover, definitions and references from unsaved text. Blood 0.0.19 offers no completion (A12, RAN).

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
3. **`probes/` is the conformance suite.** Every behavior marked RAN here has a program there. An upgrade is a pull request that changes the pin and passes every probe on each supported OS and major, in dev and release, before any framework code is touched.
4. **Undocumented dependencies are listed**, each with a probe and a fallback:

| Dependency | Probe | If it breaks |
|---|---|---|
| Slice layout in a `@repr(C)` struct | A5b | argument views, else one copy |
| Trap boundary and `blood_last_trap_*` in static libraries | P1, A3, A5 | no release on that Blood version |
| `allow_ffi` reachability from the root | A2 | change generated manifests |
| Anchor fields and `from` rows reject escapes | A7, A15 | document the hole and extend the lint of 4.3; add closure scopes |
| `caps: []` holds at glue roots | A9 | drop the claim |

5. **Negative probes count.** A7's rejected programs must stay rejected. An upgrade that accepts one has weakened PGOOD's safety and blocks the release.
6. **Cadence.** Try each Blood release; adopt one only when it brings a fix or feature we want.
7. **Bugs in Blood are filed and fixed in the maintainer's fork**, [github.com/eeeebbbbrrrr/blood](https://github.com/eeeebbbbrrrr/blood), with the probe as the reproduction. Never file anything with the Blood project itself. Workarounds name the issue and the condition for removing them.

Wanted in Blood, in order. These too are filed only in the fork:

| ID | Change | Removes |
|---|---|---|
| U1 | `Ptr.view(len)` under `std.Unsafe` | the `Lent` layout trick |
| U2 | A root grant of `std.Unsafe` to a named dependency | tool-managed copies |
| U3 | Contain traps in closures passed to C | D7 |
| U4 | Attributes with arguments on functions | most annotation blanking |
| U5 | Stack-overflow trap in library builds | manual recursion checks |
| U6 | `MutPtr.view_mut(len)` | positional writes (03) |
| U7 | Atomics at an address | the shared-memory shims (05) |
| U9 | Generic service operations | per-type helpers (05) |
| U10 | `split` over a `view str` | hand-written scanning in parsers (03) |
| U12 | Inferred `from` rows of generic functions include callbacks (and clones); bulk copies keep their elements' borrows (4.3, H1 and H2). This is a soundness bug, so it comes first; [filed on the fork](https://github.com/eeeebbbbrrrr/blood/issues/3) | the lint in 4.3 |
| U11 | Diagnostics as structured data; server error fields from the `pg` client | parsing text (06) |

U8, freeing a box whose guard trapped, is withdrawn: 02 no longer uses that box.

None is required for the plan.

## 9. What each spec inherits

| Spec | Must use | Decides |
|---|---|---|
| 01 bindgen | `pgsys` names, `bundle Raw`, guarded by default, shims that return a status with out-parameters, one output per install | reading headers, layouts, bitfields, wrapper classes, the cache |
| 02 errors and memory | `PgoodFrame`, aborted frames, `Context`, anchors, `subxact` | the fields of `Error`, soft errors, no-throw callbacks, long-lived contexts |
| 03 types | anchors, the single view-minting file, `from { cx }` results, the UTF-8 rule | copy costs per type, detoast, builders, expanded objects |
| 04 functions and schema | `@pg.*` syntax, item model with types as written, glue as the only export site | attribute list, `SqlType`, SQL ordering, upgrade SQL |
| 05 server APIs | the standard wrapper for every entry, no closures to C, lenders for SPI and slots | SPI, SRFs, GUCs, triggers, hooks, workers |
| 06 tooling | `.pgood/pg<V>/ws`, projection rules, pinned toolchain, export list | commands, configuration, cluster management, LSP proxy, packaging |
| 07 rules and `pgapi` | the shapes `pgood` defines (`Context`, `Anchor`, `Error`), wrapper classes | rule format, verdicts, analysis, generated services, hooks, callback tables |

## 10. Test strategy for the architecture

- **Boundary suite** on every major and OS: error, trap, nested error, nested trap, trap in a subtransaction, swallowed error, two libraries. Checks SQLSTATE, open subtransactions, `CurrentMemoryContext`, and that the same backend still answers.
- **Assert-enabled Postgres** in CI, so leaked pins, locks and wrong resource owners fail loudly.
- **Leak runs**: 300,000 caught errors must not grow backend memory. Trap growth is recorded, not asserted to be zero.
- **Rejection suite**: programs that must not compile, with the expected code (section 8, rule 5).
- **Projection properties**: for generated sources and every major, line count and line lengths are unchanged, projecting twice changes nothing, and text outside annotations and excluded units is identical.
- **Export audit**: the final library exports the list and nothing else.

## 11. Probes

Done, on macOS arm64, in dev and release where the mode can matter, on all five majors where a server is involved. Each links to a program in [`probes/`](../../probes/).

| ID | Question | Result | Probe |
|---|---|---|---|
| A1 | Do the four packages, layers over `std.Unsafe`, borrowed text arguments (inline and compressed), palloc results, child contexts, `subxact` and nested SPI work in a server? | RAN: yes. 20,000 caught errors left no stray contexts. | `workspace`, `boundary` |
| A2 | Who may hold `std.Unsafe`? | RAN (checked): `pgood`, if one unbroken chain of `allow_ffi` edges reaches it from the root. An author package without `ffi` is refused `pgsys.Raw` and accepted for `pgsys.Shim`. | `arch/authority` |
| A3 | Do aborted frames and subtransaction rollback work? | RAN: yes. Without the abort mark, a catch hides the error. Without the rollback, a few traps break the session; an assert-enabled server aborts. | `workspace` |
| A4 | Can two libraries share a backend? | RAN on macOS and Linux x86-64: yes, with errors and traps nested three deep, both ways, 4,000 times. On Linux without an export list the backend dies. | `arch/two-libraries` |
| A5 | What does a trap in a callback do? | RAN: a closure passed to C exits the process with 101. A named `@c_fn` is contained. | `arch/callback-traps` |
| A5b | Can a borrowed slice be made from an address? | RAN: yes, through `Ptr<Lent>`. | `arch/borrowed-slice` |
| A6 | What does deep recursion do? | RAN: segmentation fault, in dev as well as release. | `arch/callback-traps` |
| A7 | Does the checker enforce context lifetimes? | RAN: yes, for the programs in 4.3, unless a `mut` callee writes nothing. | `arch/lifetimes` |
| A8 | Does the section 1 example compile for two majors after projection? | RAN: yes, against stubs. The probe takes the example from this document. | `arch/example`, `codegen/projection` |
| A9 | Does `caps: []` block host access? | RAN (checked): neither glue nor the author's package can provide `Fs`, and the author cannot ask for more than glue has. | `arch/authority` |
| A10 | Are layer calls inlined in release builds? | RAN, by disassembly of F7: direct calls to the C shims. Dev builds do not inline them. | `pgapi-shape` |
| A12 | Does `blood lsp` serve a generated workspace from unsaved text? | RAN: yes, at identical positions. No completion (06). | `tooling/lsp` |
| A13 | Can an external package depend on a workspace member? | RAN: no. It can use one it does not list, which section 7 does not rely on. | `arch/authority` |
| A14 | Does Blood's runtime survive `fork` from a preloading postmaster? | RAN: yes (02, 05). Linux belongs to AR-2. | `runtime/fork` |
| A15 | Are anchors sound through `Map` and enum payloads? | RAN: yes for the holders. No through some generic functions and bulk copies: 4.3 lists the holes and adopts a lint. | `arch/lifetimes` |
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
| Trap leaks accumulate in pooled backends | No traps on user input; count traps per backend and report them |
| A wrongly listed nothrow function throws | Small reviewed list; assert builds check `PG_exception_stack`; when unsure, guard |
| Generated workspaces are large | Bindings are cached per install and linked in. Blood's own store is not shared: 127 MB for one major with all of `pgapi` (F8). 06 measures it and `pgood clean` removes it |
| x86-64 builds use AVX2 by default and fail on older machines | The release and package profiles set a baseline CPU explicitly (06 section 12) |
| Projection confuses authors | `pgood expand --pg 17` prints it; positions never move |

## 13. Work items

| ID | Work | Depends on | Accepted when |
|---|---|---|---|
| AR-1 | Move A1 to A9 into `probes/` with one runner | none | **Done.** `probes/run` reproduces every RAN claim in section 11, with its controls |
| AR-2 | Run P1, P2 and A1 to A9 on Linux x86-64 and arm64, majors 15 to 19 | AR-1 | results recorded; A11 closed |
| AR-3 | Close A13, A15 and A16 | AR-1 | **Done.** A13 and A16 have results; A15 adopted the lint in 4.3 |
| AR-11 | The lint of 4.3 in `pgood check` | TOOLING-5 | the five hole programs in `probes/arch/lifetimes` are refused, and their fixed forms accepted |
| AR-9 | Rejection suite | RUNTIME-W5 | every row of the 4.3 table, and every rejection in 07 section 6, is a test |
| AR-10 | File the wanted changes of section 8 in the maintainer's fork of Blood, never with the Blood project, each with a reproduction | AR-1 | issues in the fork linked from section 8 |

Four items moved to the spec that owns the work, so that each has one owner: AR-4 is RUNTIME-W2, AR-5 is TOOLING-5, AR-6 is RUNTIME-W4 to W6, AR-7 is TOOLING-6 and AR-8 is TOOLING-7.
