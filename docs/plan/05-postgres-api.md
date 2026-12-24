# 05. Postgres API

The server API beyond data types: SPI, settings, hooks, triggers, workers, shared memory, relations, WAL, transactions, access methods, scan providers, decoding and planner trees. Serves R4, R8 and R11. Follows [00-architecture.md](00-architecture.md) and uses the entry points, wrapper classes and `Held` state of [02-runtime-safety.md](02-runtime-safety.md). Most of this surface is generated; [07-rules-and-pgapi.md](07-rules-and-pgapi.md) owns the generator's side, and the table below says which part is which. Data conversion, SRFs and aggregates belong to 03; annotations and SQL to 04; errors and contexts to 02.

> **Mostly for the next version.** SPI and settings (sections 3 and 4) are part of the first one (API-4, API-5). The handwritten APIs designed here (workers, shared memory, WAL, triggers, access methods) are not part of the first version, which reaches all of them through generated bindings ([REQUIREMENTS.md](REQUIREMENTS.md)). Hooks and callbacks are in the first version, but generated. What this document found out about Postgres's behavior still holds, and is input for the generator.

**Evidence.** Blood 0.0.19, source at commit `ffbc467`; pgrx 0.20.1; Postgres 15.19, 16.15, 17.11, 18.6 and 19rc1, all assert-enabled, macOS arm64. The suites that took over from the probes also pass on Linux x86-64 and arm64. RAN, VERIFIED and ASSUMED mean what they mean in 00. RAN results marked "checked" were type-checked only. Probe IDs are in [section 17](#17-probes). Snippets marked *illustrative* have not been compiled.

## 0. What is generated and what is written by hand

R13 rules out hand-written Blood that tracks Postgres's internal APIs major by major. So hand-written code is limited to things the headers do not describe: Aorta's own concepts, and operations that combine several C calls. It lives in `aorta`, is written in Blood, and reaches Postgres through `pgsys`. Section 2.10 says what that means for each operation.

| Section | Generated in `pgapi` | Hand-written in `aorta` | Dropped |
|---|---|---|---|
| 3 SPI | | all of it. SPI is a stack of connections with its own memory rules, and it changes little. | |
| 4 Settings | C variables and definitions, by glue | `with_settings`, `set_setting` | |
| 5 Hooks | argument structs, `Prev` types and chain wrappers for **every** hook variable | the four modes, `depth()`, aliases that span majors | the chosen list of supported hooks |
| 6 Workers | | all | |
| 7 Shared memory, locks | raw lock, latch and DSM calls | `Locked`, atomics, `SpinCell`, `Ring`, `SharedMap`, `Condition` | |
| 8 Relations, scans | open, close, scan, slot access, descriptors, statistics | `SlotWriter`, page locks and page views, writes with index maintenance | the `Storage.open` and `Storage.scan` family |
| 9 WAL | generic WAL handles, record reading | record insertion with its critical section | |
| 10 Transactions, triggers, caches | syscache getters, snapshots, XIDs, subtransactions | `transaction`, callbacks, `Session`, `Trigger` | |
| 11 FDW, custom scan, index and table AM | wrappers and companions for **every** callback table, table access methods included | plan-data packing, `build` driver | friendlier companion names (`begin`, `next`, `estimate`); they become example code |
| 12 Decoding | as 11 | `PluginOut` | |
| 13 Trees | node views, the `Expr` enum, constructors | `walk` and rewrite | |

Snippets below that call a generated operation use its C name. Where an older friendly name appears in a table of behavior, the C function beside it is what exists.

### Decisions

| # | Decision | Why |
|---|---|---|
| 1 | Anything that is a C static (a setting, a shared struct, a cached plan, backend state) is an **author service** whose layer glue supplies. | Blood has no mutable globals; this extends 00's `Settings`. |
| 2 | Callback tables (FDW, index AM, table AM, custom scan, decoder) are **companion functions on an annotated state struct**, named after the C members. | Trait methods cannot declare `needs` (API-P4). An absent function becomes a NULL slot, which Postgres gives meaning to. |
| 3 | State that lives across callbacks is a Blood value parked as 02's `Held<T>`, freed by a memory context callback. | Owns `Vec` and `str`; survives errors and traps; no limit on how many (TYPES-P2). |
| 4 | **Each entry point provides only the services valid there.** A decoder cannot run SPI; an abort callback cannot touch relations. This binds safe code. Code that holds `pgsys.Raw` bypasses it. | A compile error instead of a crash. pgrx has no equivalent. |
| 5 | Hooks default to `before` or `after`. The generated wrapper calls the rest of the chain with no Blood frame live. | No `PG_TRY` around a whole query, no missed chain call. |
| 6 | Postgres handles are `linear`; what they lend is anchored. | Use after close, a stale slot row and a forgotten release do not compile (API-P3). |
| 7 | Generated `_PG_init` runs no Blood unless the author asks. | Less to go wrong in the postmaster. 02 closed 00's A14 for macOS only. |
| 8 | Shared memory is read and written by value, or in place through a named function. | A slice minted from an address is read-only (API-P5). |
| 9 | Table access methods use the same generator as every other callback table. Their signatures follow each major. | R11 and R13. 44 or 45 callbacks, some of which change in every major, so authors gate with `@pg.only`. |
| 10 | Operations do what the C functions under them do. Aorta adds no privilege checks and no checks for misuse: a type refuses it, or the documentation names it. | [REQUIREMENTS.md](REQUIREMENTS.md); 2.9 and 07, section 8 |

## 1. Findings that shape the design

| Finding | Status | Consequence |
|---|---|---|
| Traits are "strictly pure": a method cannot declare `needs`. No associated types. No generic service operations. | RAN; `compiler/resolve/items.blood` | Decision 2. Generic helpers are free functions over plain operations. |
| `std.hot` keeps an owned value behind a `u64` handle, but its table has 65,535 usable slots, and a trap leaves a box *taken* until an empty value is put back. | RAN: 200,000 trap-and-drop cycles | `Held<T>` instead (02, section 6.4). The probes below ran with boxes; the callback protocol is the same. |
| The checker ends the borrows of a `mut` argument only if the callee writes to it. It reads a function's body, across packages too, and not the word `mut`. A service operation has no visible body, so its `mut` always counts. | RAN ([`lifetimes`](https://github.com/eeeebbbbrrrr/aorta/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/api/lifetimes)), checked; VERIFIED `check_deferred_mut_acquire` in `compiler/own/check/calls.blood` | A hand-written method that makes earlier results stale must write a field of the handle or pass it `mut` to a service operation. Otherwise stale rows compile. |
| A stored value may not hold views, slices or closures, nor `linear` fields. | RAN, checked | State keeps raw or kept handles, not `Text` or `Relation`. |
| A boxed value made before `fork` works in the child and is private to it. | RAN on macOS | Agrees with 02, section 10.1. |
| `ereport(ERROR)` zeroes `InterruptHoldoffCount` before the jump. `LWLockRelease` then asserts, or in a release build underflows and blocks interrupts. | VERIFIED `errfinish` in `elog.c`; RAN: an assert-enabled backend aborts in `lwlock.c` without a fix. The release-build half has not run | A release does nothing while an error waits (02, section 2.5). pgrx does the same (`release_unless_elog_unwinding`). |
| Outside a transaction the nest level is 0. | VERIFIED `TopTransactionStateData` in `xact.c` | A trap there has no subtransaction to roll back. |
| `RollbackAndReleaseCurrentSubTransaction` on a top-level transaction is `FATAL`. | RAN on all five majors | A worker that traps inside its own transaction needs a different cleanup. |
| A function needing a service its root does not provide is refused with `service_wiring`. | RAN, checked | Decision 4. |

One test extension covered an `ExecutorStart` hook, a foreign data wrapper, an LWLock-guarded struct and a background worker, chained with `auto_explain`. Each was made to raise, to propagate a Postgres error, and to trap. Output was identical on all five majors in dev and release builds (API-P2).

## 2. Shared machinery

### 2.1 Services

The core services `Mem`, `Errors` and `Log` come from 00 and 02. `Spi` is section 3. Postgres's own functions are in the generated `pgapi` services, one per header. This document adds two hand-written ones:

| Service | Covers |
|---|---|
| `Storage` | slot writing, page locks and views, row writes with index maintenance |
| `Ipc` | declared locks, atomics, conditions, worker handles |

Two more exist only at some roots:

| Service | Provided to |
|---|---|
| `TopXact` | worker mains: start and commit top-level transactions |
| `Commit` | procedures with a parameter `mut p: aorta.Procedure`: commit and roll back (section 3) |

`needs { aorta.TopXact }` in an SQL function is a compile error, where C gives a runtime failure. So is an `aorta.Procedure` as a parameter of a function. Whether a procedure may commit in one call is up to its caller, and only Postgres knows it.

### 2.2 What each entry provides

`pgapi` services come in three groups by the state their functions need: `anytime`, `session` (attached to a database) and `transaction` (07, section 3.5). The generated table in 07 section 5.7 is what glue uses; this is its summary.

| Entry | Mem, Log | `pgapi` session | Spi, Storage, `pgapi` transaction | Ipc | Extra |
|---|---|---|---|---|---|
| SQL function, trigger, FDW, AM, custom scan | yes | yes | yes | yes | |
| Executor, planner, utility hooks | yes | yes | yes | yes | |
| `ClientAuthentication` | yes | no | no | atomics | |
| `finally` hooks | Log only | no | no | atomics | error in flight (02, section 8.1) |
| `emit_log` | no | no | no | no | pure Blood, fixed output buffer (02, section 8.1) |
| Setting check | no | no | no | no | pure Blood |
| Transaction: pre-commit | yes | yes | yes | yes | |
| Transaction: commit, abort | Log only | no | no | atomics, `set_latch` | 02's `CallbackSafe` |
| Cache invalidation | no | no | no | no | pure Blood |
| Logical decoding | yes | yes | no, except catalog reads | yes | `Decode` |
| Worker main | yes | in `transaction` | in `transaction` | yes | `TopXact` |
| WAL redo | yes | no | no | no | `Redo` |

**Releases are not offered in callbacks.** Commit, abort, invalidation, reset and exit callbacks cannot release a pin, a page lock, a relation or anything else that a resource owner holds. Postgres releases those itself, some before the callback and some after it. In an abort callback, releasing a query's pin raises an ERROR, and on 19 unlocking a page corrupts the interrupt counter (RAN). Those services are missing there, so it does not compile. Releases belong in `defer`.

`Spi` and the transaction services are provided to a worker's root, since the closure passed to `transaction` runs in that frame. So using them outside a transaction compiles. Aorta does not check it; the documentation of `@pg.worker` says so. The author's own services (2.3) are provided everywhere. A package holding `pgsys.Raw` bypasses the whole table.

### 2.3 C statics as author services

```blood
@pg.shared
pub service Shared {
    fn totals() -> aorta.Locked<Stats>;
    fn hits() -> aorta.AtomicU64;
}
@pg.session
pub service Cache { fn regions() -> aorta.Session<Regions>; }
@pg.plans
pub service Plans {
    @pg.plan("select id, name from places where id = $1", "int8")
    fn by_id() -> aorta.StaticPlan;
}
```

For each operation glue emits one C static and a layer returning a handle to it. Handles are `Copy` structs with private fields. A `blood test` provides its own layer, so logic over shared state is tested without a server. A generic handle returned from a glue layer compiled, and a test using a fake lock passed (API-P3).

In an annotation `$` is a plain character (04, section 2.1), so a parameter of `@pg.plan` is written `$1`. In a Blood string it starts interpolation, and there it is `$$1`. That is easy to get wrong, so `aorta check` warns when an SQL literal passed to `query` or `run` interpolates a value.

### 2.4 State across callbacks

02 section 6.4 owns `Held<T>`, its context callback and `Bound<T>`. FDWs, access methods, custom scans and decoders all use `Bound<T>`. The rule for each callback table says where its state lives: which struct member holds the pointer, which context bounds it, and which companion creates it (07, section 3.4).

Lifecycle, as run in API-P2 with a `std.hot` box in the place `Held` now has:

1. The C wrapper allocates the block in the context that defines the lifetime.
2. Normal end, error, trap and `LIMIT` all end in that context's reset, which drops the value. After 35,000 traps mid-scan the live count was 0.
3. After a trap the state is empty: there is no value to lend. Another callback gets SQLSTATE `XX000`, "state lost after an earlier failure".
4. Re-entering the same state is refused, not undefined.

A trap leaks what the taken value owned.

**What state may hold.** Owned Blood data, `Copy` data, and raw pointers. A Postgres value is kept beside the state, through a `Keep` (02, section 6.6). State may not hold `Text`, `Relation` or anything else with an anchor.

### 2.5 Companion functions

```blood
@pg.callbacks(FdwRoutine, name: "places_fdw")
pub struct Places { at: u64, names: Vec<str> }

pub fn Places.BeginForeignScan(cx: aorta.Context, node: aorta.Ref<pgsys.ForeignScanState>, eflags: i32) -> Places
    needs { aorta.Spi } fails { aorta.Error } { .. }
pub fn Places.IterateForeignScan(mut s: Places, node: aorta.Ref<pgsys.ForeignScanState>, mut out: aorta.SlotWriter) -> bool
    needs { aorta.Storage } fails { aorta.Error } { .. }
```

Rules for the generator (04):

- It looks for `pub fn <Struct>.<member>` in the same namespace, where the members come from the C struct in the target's headers. A new major's callbacks therefore appear without an Aorta change.
- Missing and required: an error at the annotation. Missing and optional: a NULL slot.
- A near miss (`Places.IterateForeignScn`) is a warning, since the function would silently never run.
- A wrong type surfaces when Blood checks glue; 04 maps it to the author's function.
- `needs` may be any subset of what the entry provides (2.2).

| Alternative | Verdict |
|---|---|
| A trait with default methods | Impossible for anything that touches Postgres (API-P4). Defaults also cannot say "absent". |
| A service and layer per provider | Works, but every operation is written twice and state becomes a parameter anyway. |
| One annotation per function | Same power, noisier. |

### 2.6 Releases and locks

Release operations cannot fail in Blood's type system, so they can be used in `defer`. What they do after a caught error is 02's.

**LWLocks and subtransactions do not mix.** Subtransaction abort calls `LWLockReleaseAll` (VERIFIED, `AbortSubTransaction` in `xact.c`), which releases locks taken *before* the subtransaction too. A guard held outside then protects nothing. SPI has the same effect when a query runs a PL/pgSQL exception block. No type can refuse this, because a closure may use every service of the function around it. So the documentation of both guards says it: **take what you need, release, then call.** `Locked.update` holds the lock for one closure and is the form shown first.

### 2.7 Callbacks that must not throw

Commit, abort, invalidation, exit and setting-check callbacks use 02's no-throw wrapper. An error after commit is a `PANIC` in Postgres (`AbortTransaction`, "already committed"). 02 reports a failure or trap there at `WARNING` and drops it. The author's function may not declare `fails`.

### 2.8 Generated `_PG_init`

02 owns the template and its stage bits, since `_PG_init` can run twice. The stages, in order: settings, then `MarkGUCPrefixReserved`; the author's `@pg.init` function, if any; shared memory requests; resource managers; custom scan registration; static workers; transaction and invalidation callbacks; hooks last.

`@pg.extension(preload: "required")` declares that the library must be in `shared_preload_libraries`. It is implied by static workers, resource managers and, on 15 and 16, shared memory. Aorta does not check it. Postgres raises an ERROR for resource managers and logs a message for workers. Shared memory that was never set up is a null pointer, and its handle returns an error instead of reading through it. `@pg.init` runs through the standard wrapper and may run in the postmaster, so on Linux its use there waits for RUNTIME-P12.

One library registers one relcache callback, one syscache callback per cache and one transaction callback, and calls the declared functions from Blood. Postgres allows only 10 relcache callbacks per backend (`MAX_RELCACHE_CALLBACKS` in `inval.c`) and has no way to unregister them.

### 2.9 Privileges

**Nothing in Aorta checks privileges, except where Postgres does.** `table_open`, `FunctionCallInvoke` and the executor's `ExecSimpleRelation*` functions check none, and neither do the operations built on them, row writes in section 8 included. SPI checks everything, because it runs SQL.

The documentation line of each operation says "Checks no privileges". An author who acts for the current user calls `pg_class_aclcheck` and its relatives, which are generated from `utils/acl.h`, or uses SPI.

### 2.10 What is Blood and what is C

C is generated: wrappers that pass a call on, and entry points through which Postgres calls Blood. One helper catches errors (02). Earlier drafts did more in C. Each of those can be Blood over thin wrappers. That is a judgment from reading; none has been rebuilt and run in that form yet.

| Operation | In Blood | Left in C |
|---|---|---|
| Row writes, `bulk_insert` | the whole sequence: make the `EState` and `ResultRelInfo`, open indexes, fill the slot, insert, clean up | nothing |
| `SlotWriter` | clear, store cells, `ExecStoreVirtualTuple` | nothing |
| WAL record insertion | enter the critical section, apply the edits, mark dirty, insert, set LSNs, leave. Only `aorta`'s own code runs there, never the author's. A Blood trap in it must become a PANIC (ASSUMED) | wrappers for the macros `START_CRIT_SECTION`, `END_CRIT_SECTION` and `PageSetLSN` |
| Index build | `ambuild` parks the state, calls `table_index_build_scan`, takes the state back and finishes | the entry point for `row` |
| `DeadTids.filter` | the loop | one wrapper that calls the function pointer Postgres passed |
| `walk` and rewriting | collecting children, recursion, substitution | the entry point that `expression_tree_walker` and `expression_tree_mutator` call for each child. One entry into Blood per node; not measured |
| Read streams | the list of blocks and the function that hands out the next one | the entry point that the stream calls |
| Cache invalidation, setting assignment | bump a counter; decide who is affected | one entry point each |
| `Condition.wait_until`, `SharedMap`, `SpinCell` | the sequence of calls. Under a spinlock only `aorta`'s load and store run | wrappers, among them the macros `SpinLockAcquire` and `SpinLockRelease` |
| `@pg.in_place` | the author's function | a wrapper that passes the address back in, because Blood cannot make a mutable view from one (API-P5) |
| `aorta.transaction`, worker start-up | the sequence, the abort included | nothing |
| Hook modes, `depth()` | `around` and the counter | the entry point, which calls the chain before or after Blood |

## 3. SPI

For authors: [Queries](../queries.md). The code is `runtime/aorta/query.blood`.

**There is no connection to see.** Each call opens SPI, runs the statement, takes the table of the result and closes SPI:

```text
arguments and text into cx  ->  SPI_connect  ->  SPI_execute_with_args  ->  MemoryContextSetParent(tuptabcxt, cx)  ->  SPI_finish
```

The first design had a linear `SpiConn`. It was dropped, because two of them can be ended in the wrong order, which Blood's types do not see and SPI does not allow. What makes the short form right, read in `spi.c` of 15.19, 16.15, 17.11, 18.6 and 19rc1:

- All of a result, its description included, is in one memory context, `tuptabcxt`. Moved below `cx`, it lasts as long as `cx`, and `SPI_finish` frees only what is still below SPI's own context.
- SPI walks its list of tables only at the end of a subtransaction, for connections that are still open. Ours is closed by then.
- Between `SPI_connect` and `SPI_finish` only Postgres can fail. What it raises leaves the connection to the end of the transaction or subtransaction, as in C.
- No code of the author runs while SPI is open, so its memory context is never the current one for that code.

| Built (API-4) | |
|---|---|
| `cx.value(sql, args)?` | one value. It is copied if it has up to 8 kB, and the table is freed at once, so a loop keeps nothing else; if it is larger, the table stays |
| `cx.rows(sql, args)?` | `[Row]`, of any statement that gives rows |
| `cx.run(sql, args)?` | the number of rows |
| `r.get<T>(n)?`, `r.named<T>(name)?` | a column. Read in place, unless Postgres has to unpack it |
| `r.any(n)?`, `r.columns()?` | for a query that is only known when it runs |
| `cx.quote_ident(s)?`, `cx.quote_literal(s)?` | |

Measured on Linux x86-64 with Postgres 18, a release build, and the same function in C and in pgrx 0.20.1. The machine was busy, so differences of a few percent say nothing:

| | C | Aorta | pgrx |
|---|---|---|---|
| `select $1 + 1`, one value, for each call | 4.5 µs | 4.9 µs | 4.9 µs |
| the same with a plan that is kept: in a static variable in C, found by its text here, in a thread-local in pgrx | 1.27 µs | 1.54 µs | 1.57 µs |
| 100,000 rows with an `int8` and a `text` | 8.7 ms | 12.5 ms | 24.5 ms |
| the same with `cx.each` | | 9.4 ms | |

Where the time of 100,000 rows goes (`perf`, amd): about 3.5 ms of C's and 4 of ours is the kernel handing out fresh pages for all the rows, which a cursor saves by using one batch's memory again. What we need beyond C is the guard around `SPI_getbinval` for each value, about 1 ms, the list of rows, about 0.7, and the check of the column's type.


| Built (API-4b) | |
|---|---|
| `cx.prepared(sql)` with `value`, `rows`, `run` | a plan that is kept for the session, found by its text and the types of the values. 32 buckets of 8 in the memory of the session; the one that was used longest ago makes room, but never one that is running |
| `cx.cursor(sql, args)?`, `cx.scroll_cursor(sql, args)?`, `cx.find_cursor(name)?` | a linear `Cursor` with `fetch`, `fetch_back`, `move_by`, `move_to`, `close`, and `keep`, which leaves it open and gives its name. A batch is a context of its own that the next fetch empties. The portal is looked up by name each time, because SQL or a rollback can end it |
| `cx.each(sql, args) { r => .. }?` | a loop over a cursor |
| `cx.execute(sql, args)?` | an `Outcome`: rows, count, SPI's code, and `columns()?` also without rows |
| `r.tuple()?` | the row as an `aorta.Tuple` |
| transition tables | no API, for `value`, `rows`, `run`, `execute` and kept plans. Glue gives a trigger function the layer `Spi.Within(event, false)`, which registers them with each connection that it opens. A kept plan is found by the trigger's table too, because the same text over another table has other columns. A cursor does not see them: since 15.20, 16.16, 17.12 and 18.7, `SPI_finish` closes every portal that belongs to such a connection (`DropQueryEnvPortals`), because the tables end with it (RAN on 18.7 and 19.0: the portal was gone; before, it read freed memory unless one took care). The error 42P01 has a hint that names `rows` |
| `mut p: aorta.Procedure` with `p.cx()`, `p.commit()?`, `p.rollback()?`, and both `_and_chain` | commit in procedures, below |
| `p.cursor(sql, args)?` | a linear `HeldCursor` with `fetch` and `close`, for a loop that commits. Its portal is pinned, as PL/pgSQL does for `for r in select`, so `SPI_commit` keeps its rows |
| `p.call(sql, args)?` | `call` and `do` that may commit themselves, and `set transaction` |

The compiler refuses these, in `query_rows.blood` and `cursors.blood` of [`wrong`](../../tool/testing/live/wrong): a row after its context was deleted, a text after a reset, a text kept outside `cx.scratch`, a value of a child context that is returned, and a query in a function that does not say `needs { aorta.Spi }`. Also a batch that is read after the next fetch, after the cursor moved or was closed, a cursor that is never ended, and a text kept outside the block of `cx.each`. For procedures, `commits.blood`, `held_cursors.blood` and `procedures.blood`: a row, a text, a context or a batch that is used after a commit, a cursor of `p.cx()` across one, a held cursor that is never ended, and an `aorta.Procedure` in a function.

Commit in procedures, compared with the same procedure in PL/pgSQL where that can do the same (`commits.blood` of [`runtime/tests`](../../runtime/tests)):

- **What is unsafe after a commit** is a value that is still stored elsewhere (nobody keeps its table), an ordinary cursor, a relation or lock, and a snapshot. The first two borrow from `p`, and what ends a transaction takes `mut p`, so the compiler refuses them. Numbers, Blood's own memory, `Cache`, `Session` and kept plans stay, and nothing refuses them.
- **Arguments are fetched whole at the start**, so they outlast the commit without borrowing from `p`. `aorta.Any` is refused, because its type is known only at run time. The context of the transaction is made the current one by the first `p.cx()` and not before: fields of a composite are copied into the current context while the arguments are read, and the first version lost them at the first commit.
- **`p.cx()` is emptied at each commit**, so a loop does not grow: after 1000 commits with 10 kB each, a session has the memory that it had after 500, to within 100 kB.
- **There is no snapshot after a commit.** `p.cx()` takes one. `p.call` does not, because `set transaction` must come first.
- **A commit that fails can be caught**, which PL/pgSQL cannot do. The next transaction has begun, and held cursors go on, unless it was the cursor's own query that failed: then it is gone (34000). `PersistHoldablePortal` fails before Postgres has forgotten the snapshot of the CALL, so Aorta clears `portalSnapshot`. Without that a server with assertions stops at the next query.
- **A commit within `with_setting` is refused** (2D000), also one of a procedure that is called there. It would end the level of settings, which `with_setting` then ends again: a server with assertions stopped.
- **Not refused when compiling: a relation, lock or snapshot that was opened with `pgapi`.** Those handles borrow nothing. Refusing them needs a context or a `Procedure` in each function of `pgapi` that opens something. The page for authors says to close them before.
- **An error in a subtransaction** that is open after a commit leaves it open, as before one (02, section 4.3).

Decisions:

- **`value` asks for as many rows as `into` in PL/pgSQL does** (`exec_stmt_execsql`, the same in five majors): one for a select, two for a statement that writes, where a second row is the error P0003. Before that, `insert .. select .. returning` stopped after one row of three, without a word (RAN on 18). Always two would make a select look for a row that nobody needs, which can mean a whole table, and `for update` would lock it. PL/pgSQL knows the kind of statement from its plan; here a text that begins with `select` gets one, any other two, and one with a `;` has no limit. SPI's code then says whether it wrote.
- **`read_only` follows the volatility of the function**, as in PL/pgSQL. The maintainer decided this. Glue calls a function that is `stable` or `immutable` with the layer `Spi.Within(0, true)`, all others with `Spi.Live`, whose queries may write. So there is one function for rows and not two, and nothing depends on whether the transaction has written.
  - **What it costs**: a query of a volatile function takes a snapshot of its own. On amd (18, release, one connection, a busy machine) one value took 5.6 µs in a volatile function and 5.1 µs in a `stable` one, and 1.75 and 1.57 µs with a kept plan. The table above was measured with read-only queries on all sides.
  - pgrx goes by whether the transaction has written. With that rule `rows("insert .. returning")` fails in a new transaction and works in one that has written, and a `stable` function sees rows of the command that calls it (RAN on 18).
- **`run` assigns no transaction number of its own accord.** A statement that writes gets one from Postgres. So a `run` that only reads works on a standby.
- **A tuple of arguments**, as in `cx.function`. The types come from Blood, and `Option<T>.None` is a typed NULL.
- **A column of another type is an error that names both.** A domain is read as its base type, and what is binary coercible as that.
- **Types of the author** are not read with `get`. `r.any(n)?` has them, or `x::text` in the query.
- **`$1` stays as it is in a Blood text**, because only a letter begins a variable there.

Every function of `spi.h` and `spi_priv.h`, in 15 to 19:

| | Covered by |
|---|---|
| `SPI_connect`, `SPI_finish`, `SPI_execute_with_args`, `SPI_result_code_string` | `value`, `rows`, `run` |
| `SPI_execute`, `SPI_exec`, `SPI_execp` | the same with `()`. The last two are the old names |
| `SPI_getbinval`, `SPI_gettypeid`, `SPI_fnumber`, `SPI_fname`, `SPI_gettype` | `get`, `named`, `any`, `columns` |
| `SPI_getvalue` | `r.any(n)?` as text, or `x::text` in the query |
| `SPI_processed`, `SPI_tuptable`, `SPI_result` | read within the call. An author never sees them |
| `SPI_freetuptable` | the end of the context |
| `SPI_palloc`, `SPI_repalloc`, `SPI_pfree`, `SPI_copytuple`, `SPI_returntuple`, `SPI_freetuple` | not needed: they allocate outside SPI's memory, where the author always is |
| `SPI_modifytuple` | `aorta.Tuple`, in triggers |
| `SPI_getrelname`, `SPI_getnspname` | `aorta.Trigger`, and `pgapi` for any relation |
| the parameter `tcount` of the functions that execute | `cx.value` asks for one row. No option for the author: `limit` in the SQL says it, where the planner sees it too, and `c.fetch(n)` of a cursor takes some at a time |
| `SPI_execute_extended`, `SPI_execute_plan_extended` | `p.call` uses the first, for `allow_nonatomic`. Its receiver of rows would run the author's code inside SPI; a cursor does that better |
| `SPI_execute_snapshot` | not planned: for foreign keys, with snapshots of the caller |
| `SPI_prepare`, `SPI_keepplan`, `SPI_execute_plan`, `SPI_freeplan`, `SPI_plan_is_valid`, `SPI_getargcount`, `SPI_getargtypeid` | `cx.prepared`. An author has the plan itself never in hand |
| `SPI_saveplan` | not needed: it copies a plan where `SPI_keepplan` moves it |
| `SPI_prepare_cursor`, `SPI_prepare_extended`, `SPI_is_cursor_plan` | `cx.prepared` uses the first, to allow parallel plans. The others: not needed so far |
| `SPI_prepare_params`, `SPI_execute_plan_with_paramlist`, `SPI_cursor_open_with_paramlist`, `SPI_cursor_parse_open` | not planned: for languages that look up names of variables in a query while it is parsed |
| `SPI_plan_get_plan_sources`, `SPI_plan_get_cached_plan` | not planned: the inside of a plan, for PL/pgSQL's short cuts |
| `SPI_cursor_open`, `SPI_cursor_open_with_args`, `SPI_cursor_find`, `SPI_cursor_fetch`, `SPI_cursor_move`, `SPI_scroll_cursor_fetch`, `SPI_scroll_cursor_move`, `SPI_cursor_close` | `cx.cursor`, `cx.scroll_cursor`, `cx.find_cursor`. **From 15.20, 16.16, 17.12, 18.7 and 19.0 on, `SPI_finish` closes every cursor of a connection that has transition tables** (`DropQueryEnvPortals`); with older ones it stays open and points at tables that are gone. So a cursor never sees them, in any version |
| `SPI_register_trigger_data`, `SPI_register_relation`, `SPI_unregister_relation` | `Spi.Within` uses the first, which calls the second. The third: not needed, the connection ends with the call |
| `SPI_connect_ext`, `SPI_commit`, `SPI_commit_and_chain`, `SPI_rollback`, `SPI_rollback_and_chain`, `SPI_inside_nonatomic_context` | `aorta.Procedure`. The last is not needed: SPI itself refuses |
| `SPI_start_transaction` | not needed: it has been empty since 11 |
| `SPI_push`, `SPI_pop`, `SPI_push_conditional`, `SPI_pop_conditional`, `SPI_restore_connection` | not needed: empty, and gone in 17 |

What is known for the planned parts:

- **Kept plans follow their types.** The values of a query are of Postgres's own types, whose numbers never change. If a type of an extension becomes possible as a value, its OID is part of what a plan is found by, so a type that was dropped and made again gets a plan of its own.

## 4. Settings

**Built** (API-5). [recipes.md](../recipes.md#a-setting) is the page for authors. `tool/schema/src/settings.blood` reads the declarations, `settled.blood` writes the glue, and `runtime/aorta/settings.blood` has what runs.

```blood
@pg.settings pub service Settings {
    /// How long to wait. -1 waits without an end.
    @pg.guc(default: "30s", max: "1h", off: -1) fn timeout() -> Option<std.time.Duration>;
}
```

| Argument | Values |
|---|---|
| `default`, `min`, `max` | constants of the type. A length is text with a unit, and a case of an enum is `.Bank` or `Bank`. A default may be missing only for `Option<str>` |
| `off` | the number, below `min`, that means `.None` |
| a context | `userset` (default), `suset`, `sighup`, `backend`, `su_backend`, `postmaster`, as a bare word |
| `unit` | `ms`, `s`, `min` for a `Duration`; `kb`, `byte`, `mb`, `blocks`, `wal_blocks` for a `Size` |
| `fraction` | keeps a length as a double |
| flags | `no_show_all`, `superuser_only`, `explain`, `report`, `disallow_in_file`, as bare words |
| `check` | a `pub fn` that takes the new value, needs nothing and `fails { aorta.Error }` |
| `name` | if it cannot be the name of the operation |

The doc comment is the short description, and its further paragraphs the long one.

- **Types**: `bool`, `i32`, `f64`, `str`, `std.time.Duration`, `aorta.Size`, `Vec<str>`, a fieldless enum with `@pg.label`, and `Option` of a number, a length or a `str`. Postgres has no settings of 64 bits in 15 to 19.
- **The unit is in the type.** An `i32` with a unit is refused, because every reader would have to remember it. The limits are read by the rules of `parse_int`, but stricter: a unit is needed, and what the kept unit cannot hold exactly, or in 32 bits, is a mistake at its place. Postgres would round it.
- **Lengths in blocks** assume pages of 8 kB when limits are read, and use `BLCKSZ` when a value is. In a server built with other pages the default and the limits are other sizes.
- **`off` is told from the limits.** If there is a gap between `off` and `min`, glue has a check that refuses it with Postgres's own words. If `min` is one more, Postgres's limit does it.
- **Reading a number is one load**, and for a length a multiplication. **A string returns an owned `str`, one copy**, because a nested `SET` can free the C string while a view is alive. RAN on 16 to 19: the second `SET` in a transaction frees the first one's string, while the value from before the transaction is kept for a rollback.
- **Lists** have `GUC_LIST_INPUT`. `GUC_LIST_QUOTE` is refused for extensions, so `SET x = a, 'B c'` loses the quotes, as it does for Postgres's own settings without that flag; `SET x = 'a, "B c"'` works. The syntax is checked when it is set.
- **Check functions need nothing**: they run in the postmaster, in parallel worker startup and outside of transactions. An error becomes `GUC_check_errmsg` and friends. A trap is written as a `WARNING`, and the value is refused.
- **A default that its own check refuses** would be a `FATAL` in Postgres. Glue calls the check first and raises an error that names the setting. The compiler cannot call the function, so `aorta run` and `aorta test` find it, and show the declaration (PG0319).
- **Loaded twice.** After a failed load `_PG_init` runs again, and Postgres refuses to define a setting twice. The library counts what it has defined, and goes on from there.
- **`postmaster`** needs `shared_preload_libraries`. Whether a user has it there cannot be known when compiling. `aorta run`, `test`, `bench` and `regress` add it. Loaded later, the library raises an error that says so; Postgres's own would be a `FATAL`.
- **No assign hooks.** They must not fail and run during abort. Read the setting where it is needed. An author who needs the hook defines the setting by hand, with a layer for `callbacks.DefineCustom..Variable_assign_hook`, as [`hidden`](../../examples/hidden) does to throw kept plans away. State that is rebuilt when a setting changes (`depends:`) is not built.
- **Left out**: `internal`, which an extension can only set through a hook; `runtime_computed`, which is for the postmaster; `not_in_sample`, which only matters for Postgres's own file (it comes with `no_show_all`, as Postgres wants).
- **For a while**: `aorta.with_setting("work_mem", aorta.mb(64)) { .. }?` takes typed values, `with_settings([..])` several as text, and `set_local` lasts until the end of the transaction. They use `NewGUCNestLevel`, `set_config_option` and `AtEOXact_GUC`. After a trap the end of the transaction or subtransaction restores the values.

## 5. Hooks

> **What exists** is the layer of 07, section 5.4: `h.next()` is `around`, with the compiler asking for the chain. The annotation and the other modes below are a shorter form for later, if they are still wanted.

Every hook variable in the target's headers gets an argument struct, a `Prev` type and a chain wrapper, under its C name (07, section 5.4). This section owns the four modes and what is hand-written around them.

```blood
@pg.hook(post_parse_analyze, before)
pub fn need_where(h: pgapi.post_parse_analyze) needs { aorta.Peek } fails { aorta.Error } {
    let q = h.query
    if pgapi.Query.commandType(q) == pgsys.CMD_DELETE && !has_where(q)? {
        fail aorta.Error.new(aorta.FEATURE_NOT_SUPPORTED, "DELETE needs a WHERE clause")
    }
}

@pg.hook(planner, around)
pub fn plan(h: pgapi.planner, move prev: pgapi.plannerPrev) -> aorta.Ref<pgsys.PlannedStmt> from { h } needs { pgapi.chain } fails { aorta.Error } {
    prev.call(h)?
}
```

*Illustrative.*

| Mode | Order | Cost | Use |
|---|---|---|---|
| `before` | the body, then the chain | a guard around the rest of the chain | checks, setup |
| `after` | the chain, then the body | the same | logging, plan edits. The result is passed `mut`. |
| `finally` | as `after`, and also on error. The original error waits and always wins; the body gets `CallbackSafe` only and cannot fail (02, section 8.1). | the same | timers |
| `around` | the body calls `prev.call` | the same | replacement, retries |

In all four, generated Blood calls the chain through a wrapper. C makes no choice.

- `prev` is moved into `call`, so calling it twice is `use_after_move` (API-P3). It is not `linear`: raising an error or replacing `planner` outright is legitimate. Returning success without calling it breaks the server for all four executor hooks, `ProcessUtility` and `object_access`; the documentation of those hooks says so.
- "The chain" is the previous hook, else the `standard_` function. `Prev` is one type per hook, not `Prev<T>`: argument and result types differ, and Blood has no associated types to express that.
- `around` in `ExecutorRun` puts a Blood frame under the whole query. Traps and errors still work, but `before` and `after` are simpler and are what the documentation shows first.
- **Nesting counters.** `h.depth()` is a counter in Blood. `prev.call` returns a Postgres error as a failure, so the `defer` that lowers the counter runs. RAN (F10, [`hooks`](https://github.com/eeeebbbbrrrr/aorta/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/runtime/hooks)): after three nested failing queries it was right, and a counter without `defer` was 3 too high. A trap skips the `defer`.

**Versions.** The argument is one struct per hook with a field per C parameter, so an added parameter does not break a hook that ignores it. Code that names a parameter some majors lack is gated with `@pg.only`. The table shows what changed; it is information, not something Aorta maintains by hand.

| Hook | 15 to 19 |
|---|---|
| `ExecutorRun` | `execute_once` gone in 18 |
| `ExecutorCheckPerms` | gained `rtePermInfos` in 16 |
| `planner` | gained `ExplainState` in 19 |
| `post_parse_analyze` | `JumbleState` is `const` in 19 |
| `get_relation_info` | removed in 19; `build_simple_rel` replaces it |
| `explain_per_node`, `explain_per_plan`, `explain_validate_options` | from 18 |
| `planner_setup`, `planner_shutdown`, `join_path_setup`, `joinrel_setup` | from 19 |

Source: `*_hook_type` typedefs in each install's headers. An annotation naming a hook the target major lacks is an error suggesting `@pg.only`. `@pg.hook(relation_info)` is an alias that picks `get_relation_info` or `build_simple_rel`.

Coverage is all of them: 29, 30, 30, 33 and 37 hook variables in the installed server headers of the five majors. A hook whose rule says `raw` or `omit` has a recorded reason; `shmem_request_hook` and `shmem_startup_hook` are `omit`, because section 7 replaces them.

`emit_log` has its own wrapper and gets no services (02, section 8.1).

## 6. Background workers

```blood
@pg.worker(name: "geo refresher", database: "postgres", stop: "graceful", restart_seconds: 10)
pub fn refresher(w: aorta.Worker) needs { aorta.Spi, aorta.TopXact, aorta.Log, Settings } fails { aorta.Error } {
    loop {
        match w.wait(10000)? {
            .Stop => break ()
            .Reload | .Wake | .Timeout => {}
        }
        try { aorta.transaction() { cx => refresh(cx)? }? } catch { e => e.log() }
    }
}
```

*Illustrative. The loop, wait, transaction and recovery ran in API-P2.*

- Generated Blood installs handlers, unblocks signals and connects if `database` is given, then calls the author's function. `SIGHUP` uses `SignalHandlerForConfigReload`. `SIGTERM` uses `die` by default, so a long query cannot delay a shutdown and `wait` never returns `.Stop`. `stop: "graceful"` uses `SignalHandlerForShutdownRequest`, which lets the current round finish. That is what API-P2 ran.
- `wait` uses `WL_EXIT_ON_PM_DEATH`, reloads configuration on `SIGHUP` and checks interrupts.
- **`aorta.transaction`** takes a Blood closure (never passed to C). It starts a transaction, pushes a snapshot, lends the transaction's context, and commits. On failure it runs `AbortCurrentTransaction`, drops the waiting error, a cancel's included, and returns it as the failure. RAN: a worker alternated failing and succeeding rounds and kept going.
- An error that leaves the main function ends the worker with status 1, and Postgres restarts it after `restart_seconds`. A trap does the same. Neither restarts the server (RAN).
- Swallowed errors are invisible in a worker, so `e.log()` writes the original report to the server log.

Dynamic workers are an author service, so the function name is checked at build time:

```blood
@pg.workers
pub service Jobs {
    @pg.start(run: "refresh_one", wait: "startup")
    fn refresh_one(arg: Job) -> aorta.WorkerHandle fails { aorta.Error };
}
```

`Job` is any `@repr(C)` `Copy` struct up to 128 bytes, carried in `bgw_extra` (`BGW_EXTRALEN`); pgrx offers a string. `WorkerHandle` has `pid()`, `wait_startup()?`, `wait_shutdown()?` and `terminate()`. It is allocated in the caller's context, so it is anchored to it.

`BGWORKER_INTERRUPTIBLE` exists from 19 and is exposed as `interruptible: true`, ignored with a build warning before that. The library name is set to the real installed file name (06), which pgrx leaves to the author.

## 7. Shared memory and synchronization

### 7.1 Declared shared memory

```blood
@repr(C) @derive(Copy)
pub struct Stats { pub calls: u64, pub rows: u64 }

@pg.shared(preload: "auto")
pub service Shared {
    fn totals() -> aorta.Locked<Stats>;
    @pg.slots(64) fn per_db() -> aorta.LockedArray<DbStats>;
    fn hits() -> aorta.AtomicU64;
    fn changed() -> aorta.Condition;
    @pg.entries(10000) fn seen() -> aorta.SharedMap<Key, Seen>;
}
```

| Major | Mechanism |
|---|---|
| 15, 16 | `shmem_request_hook`, `ShmemInitStruct`, a named LWLock tranche. Preload required. |
| 17, 18 | The same when preloaded; otherwise `GetNamedDSMSegment`, attached on first use. |
| 19 | `RegisterShmemCallbacks` when preloaded; otherwise `GetNamedDSMSegment`, `GetNamedDSA`, `GetNamedDSHash`. |

Glue picks one per major behind the same service. `preload: "auto"` uses DSM where possible; `"required"` always uses the main segment.

- Element types must be `@repr(C)`, `Copy`, pointer-free (the generator rejects `Ptr`, `MutPtr` and `CFn` fields) and valid when all bytes are zero. Memory starts zeroed, with no Blood in the postmaster. `init: "name"` runs a Blood function under the init lock on first attach instead.
- The block starts with a hash of the generated layout. A mismatch, such as a new library against an old segment, is an `ERROR` instead of corruption.

### 7.2 Locks

```blood
pub fn Locked.shared<T>(l: Locked<T>) -> SharedGuard<T> needs { Ipc } fails { Error }
pub fn Locked.exclusive<T>(l: Locked<T>) -> ExclusiveGuard<T> needs { Ipc } fails { Error }
pub fn Locked.try_exclusive<T>(l: Locked<T>) -> Option<ExclusiveGuard<T>> needs { Ipc } fails { Error }
pub fn Locked.update<T: std.Copy, R>(l: Locked<T>, f: (mut T) -> R from { f }) -> R needs { Ipc } fails { Error }

pub fn ExclusiveGuard.get<T: std.Copy>(g: ExclusiveGuard<T>) -> T needs { Ipc }
pub fn ExclusiveGuard.set<T: std.Copy>(mut g: ExclusiveGuard<T>, v: T) needs { Ipc }
pub fn ExclusiveGuard.release<T>(move g: ExclusiveGuard<T>) needs { Ipc }
```

Guards are `linear`, so a lock that is not released does not compile. `LockedArray` adds `g.at(i)?` and `g.put(i, v)?`, whose bounds failures are errors, not traps.

**Data moves by value.** Reading or writing a `T` copies it. `update` is one load, the closure, one store. (The checked stub also took a starting value, because it had no memory to load from.) For large structs there are two ways to avoid the copy:

- `LockedArray`, so each access copies one element.
- `@pg.in_place pub fn bump(mut s: Big, by: u64)`. Glue exports it, and a C wrapper calls it with the real address while holding the lock. Blood allows `mut` `@repr(C)` structs and slices as export parameters (RAN). The function is reached through a generated service operation.

An upstream `MutPtr.view_mut(len)` would remove the need for the second (see section 16).

**Errors and traps under a lock** (RAN, 15,000 each way through PL/pgSQL handlers, holdoff count 0 afterwards): a failure runs `defer` and releases. A trap skips it, and `LWLockReleaseAll` during (sub)transaction abort releases. In a worker outside a transaction the process exits, and its exit callback releases. A trap can still leave a multi-step update half done. `update` stores only on success, so prefer it.

Rules for the author, stated in the documentation: do not wait on a latch or condition while holding an LWLock; take locks in declaration order.

### 7.3 The rest

| Primitive | API | Notes |
|---|---|---|
| Spinlocks | **No guard.** `aorta.SpinCell<T>` with `get`, `set`, `add` and `swap`, `T` at most 64 bytes | A trap or error while holding one hangs the server until `PANIC`. No code of the author runs under a spinlock. pgrx lets arbitrary Rust run there. |
| Atomics | `AtomicU32`, `AtomicU64`, `AtomicBool`: `load`, `store`, `fetch_add`, `fetch_or`, `compare_exchange` | Nothrow wrappers over `pg_atomic_*`. Blood's address-based atomics are closed to packages (RAN), so each is a C call. |
| Latches | `w.wait(ms)`, `aorta.wait_latch(ms, event)?`, `aorta.set_latch(pid)?` | Own wait-event name through `WaitEventExtensionNew` from 17, the generic one before. |
| Condition variables | `Condition.wait_until(ms) { ready() }?`, `signal`, `broadcast` | The predicate is a closure called from Blood; prepare, sleep and cancel are separate wrappers, with cancel in `defer`. |
| Advisory and heavyweight locks | `aorta.advisory_lock(key, .Transaction)?`, `rel.lock(mode)?` | |
| DSM | `DsmSegment` (linear), `pin`, `attach(handle)`, `ShmToc` | For custom parallel work. |
| DSA | `Dsa.alloc<T>()? -> DsaPtr<T>`; `area.get(p)?`, `area.set(p, v)?`, `area.free(p)?` | `DsaPtr` is a `Copy` offset that may live in shared memory. Lifetime across processes cannot be checked. |
| dshash | `SharedMap<K, V>`: `get`, `update`, `insert`, `remove`, `scan` | Each operation takes and releases the partition lock itself, or lends a guard. pgrx has none. |
| `shm_mq` | `MqSender`, `MqReceiver`, linear | Receives lend bytes until the next receive. |

pgrx keeps `heapless` vectors, deques and maps under one lock. `LockedArray`, `aorta.Ring<T>` (a deque over an array) and `SharedMap` replace them.

## 8. Relations, tuples and storage

**Most of this section is now generated.** `pgapi.access_table.table_open` returns a `linear` `pgapi.Relation`, `table_beginscan` a scan that borrows it, and so on, from rules that state ownership, lender and what each call invalidates (07, section 3.3). The listing is kept because it is the behavior those rules must produce and the shape API-P3 checked. The hand-written part is `SlotWriter`, page locks and views, and row writes.

Handles carry what the author has established: how a relation was locked, whether a snapshot is an MVCC snapshot, how a page is locked. Operations ask for the type they need (07, section 3.3). Nothing is tested at run time.

```blood
pub linear struct Rel<L> { .. }                      // L is the lock mode, a type
pub struct TupleDesc { .., priv rel: view Anchor }
pub linear struct TableScan { .., priv rel: view Anchor }
pub linear struct Slot { .., priv rel: view Anchor }
pub struct SlotRow { .., priv slot: view Anchor }

aorta.open(oid, AccessShare {})? -> Rel<AccessShare> aorta.try_open(oid, mode)? -> Option<Rel<L>>
aorta.open_name("public.places", mode)? -> Rel<L>    // RangeVarGetRelidExtended: safe against renames
aorta.close(move r)                                  // keeps the lock until the transaction ends
aorta.close_unlock(move r)                           // the type knows the mode
r.oid()  r.name()  r.namespace()  r.kind()  r.desc() -> TupleDesc from { r }  r.indexes()? -> Vec<Oid>
Storage.scan(r, snapshot, keys)? -> TableScan from { r }
Storage.index_scan(r, index, snapshot, keys)? -> TableScan from { r }
Storage.slot(r)? -> Slot from { r }                                   // table_slot_create
Storage.next(mut s, mut slot)? -> Option<SlotRow> from { slot }        // an index scan: Option<Found>
Storage.bitmap_scan(index, snapshot: MvccSnapshot, keys)? -> BitmapScan from { index, snapshot }
Storage.fill(mut b: BitmapScan, mut bitmap)? -> i64                   // index_getbitmap
```

API-P3 checked this with the scan as the lender. The slot as lender, lock modes as types, the bitmap scan and `IndexInfo` were checked as signatures in [`probes/rules/misuse`](https://github.com/eeeebbbbrrrr/aorta/tree/0493fb3abe7b674d8828195c834abd7abfedaf26/probes/rules/misuse), which also shows the damage in C that four of them prevent.

- **The slot lends the row, not the scan.** The slot has its own pin, so a row that was found stays readable after the scan has ended. When there is no row the result is `None`, and nothing leads to the mixture of two rows that Postgres leaves in the slot.
- **An index scan's row is `.Exact(row)` or `.Recheck(row)`.** In the second case the author must test the condition again.
- **Do not advance a scan inside a subtransaction that began after it.** This compiles. Postgres raises an ERROR if the scan has to move to another page.
- **A bitmap scan takes only an `MvccSnapshot`**, which only operations that yield one return (section 10). It is a type of its own, so no rows can be fetched from it. With another kind of snapshot, a row found by the index may have been replaced by a different one before it is fetched.
- **`IndexInfo` is a linear handle** that borrows its open index. Inserting needs an index opened with `RowExclusive` or stronger. A step that evaluates index expressions makes it borrow the `EState` as well. `BuildIndexInfo(cx, index)?` makes it, `index_insert(mut info, ..)?` takes the index from it, and `index_insert_cleanup(move info)` ends it. On 15 and 16, where C has no cleanup, that does nothing. Most authors want `Storage.insert`, which maintains all indexes.
- **New flag arguments do not appear.** 19 added `flags` to slot and scan functions; the wrapper passes the value that means "as before".

The checker rejects reading a row after the next `next`, collecting rows in a `Vec`, closing a relation before its scan, and using a descriptor after close (API-P3). In C and in pgrx each of those is a silent use of freed or overwritten memory.

- **`close` keeps the lock**, as Postgres itself does for user tables. pgrx's `PgRelation::with_lock` releases it on drop. Both forms are named here so the choice is visible.
- **Rows** read columns through 03's cell reader. `slot.row(..)` deforms once for all requested columns. By-reference columns borrow from the slot: no copy while the row is alive.
- **`TupleDesc`** iterates `Attr { name, type, typmod, not_null, dropped, .. }`. The attribute array moved in 18; 01 supplies `tuple_desc_attr`.
- **Writing**: `Storage.insert(r, values)?`, `update(r, tid, values)?`, `delete(r, tid)?` go through the executor's `ExecSimpleRelation*` functions with an index-aware state, so indexes and constraints are maintained. `Storage.bulk_insert(r)?` is a linear handle over multi-insert. They take an `aorta.Ref<pgsys.RelationData>`, which a generated `Relation` lends, and check no privileges (2.9). Raw `heap_insert` stays in `pgsys`. pgrx has none of these.
- **`Tid`** is a `Copy` struct with `block()`, `offset()`, `to_u64()`, `from_u64()`.
- Statistics counters: `r.count_scan()` and friends, as pgrx.

### Buffers and pages

```blood
Storage.read_buffer(r, fork, blockno, strategy)? -> Buffer from { r }     // linear pin, never locked
Storage.extend(r, fork)? -> Buffer from { r }
b.share()? -> SharedPage from { b }        b.exclusive()? -> LockedPage from { b }      // linear content locks; both take `mut b`
p.bytes() -> [u8] from { p }               p.item(offset)? -> [u8] from { p }           // zero copy
p.special() -> [u8] from { p }             p.free_space() -> u64          p.lsn() -> u64
p.unlock()                                 b.release()                    // two steps, both for `defer`
Storage.read_stream(r, fork, blocks)? -> ReadStream from { r }                          // 17 and later
```

- Page reads borrow shared buffers with no copy, and the borrow cannot outlive the content lock.
- **`LockedPage` has no write methods.** Changes go through WAL (section 9). `MarkBufferDirty` and `MarkBufferDirtyHint` are generated and take a `LockedPage`; the bytes are changed through `pgsys.Raw`.
- **`read_buffer` has no mode.** C's other modes return a locked, zeroed page: one call under `AccessShareLock` emptied a page of a table (RAN). They are raw. New pages come from `extend`; the block number `InvalidBlockNumber` also adds one, and the documentation says so.
- **`lsn()` belongs to the page guards.** With a pin alone, a reader can see half of an old value and half of a new one. An author may keep the LSN, unlock, lock again and compare, as B-tree and GiST do.
- **`FlushRelationBuffers` takes `mut Rel<AccessExclusive>`.** A weaker lock does not compile, nor does a call while a buffer of the relation is pinned.
- Releasing a pin while its page is locked does not compile, nor does locking a page twice through one pin. `UnlockReleaseBuffer` is not offered, since one call cannot take both the guard and the pin (`live_view`).
- **Three deadlocks compile**: locking one page through two pins, scanning a table while holding an exclusive lock on one of its pages, and reading a catalog while holding one on a catalog's page. The backend waits for itself. The documentation of `exclusive` lists them (07, section 8.2).
- `ReadStream` takes a **list** of blocks per batch, not a callback. A function of `aorta` hands the stream the next one. On 15 and 16 the same API uses `PrefetchBuffer` and `ReadBuffer`.
- `Smgr` and `bulk_write` are raw only.

## 9. WAL

**Generic WAL** is the supported way to change pages.

```blood
let x = Storage.wal_begin(r)?            // linear WalTx from { r }
defer x.abandon()                        // no-op after commit
let p = x.page(b, .Full)?                // PageMut from { x }: a private copy of the page
p.init(special)  p.add_item(bytes)?  p.overwrite(offset, bytes)?  p.put_special(bytes)?
x.commit()?                              // GenericXLogFinish
```

*Illustrative; the exact linear shape of `abandon` and `commit` is settled in API-8.* The page image is private memory, so a trap or error before `commit` changes nothing. The critical section is entirely inside `GenericXLogFinish`. **No code of the author runs in a critical section**, where any error is a `PANIC`. At most `MAX_GENERIC_XLOG_PAGES` pages; Postgres raises an ERROR for the next.

**Custom resource managers** (15 and later, preload only):

```blood
@pg.rmgr(id: 128, name: "geo")
pub struct GeoRmgr {}
pub fn GeoRmgr.redo(r: aorta.WalRecord) needs { aorta.Redo } fails { aorta.Error } { .. }
pub fn GeoRmgr.describe(r: aorta.WalRecord, mut out: str) { .. }
pub fn GeoRmgr.identify(info: u8) -> Option<str> { .. }
```

- `redo` runs in the startup process and in every standby. Any error there stops recovery, and a trap is the same. The documentation says so in bold, and `Redo` provides only record access and buffer replay.
- Emitting: `aorta.WalRecord.build(info).data(bytes).buffer(b, .Standard, bytes).insert_with(changes)?`. `changes` is a list of page edits that `aorta` applies inside the critical section (2.10).
- `decode` is available for logical decoding. IDs other than 128 must be reserved with the Postgres community; the generator reminds the author.
- pgrx has bindings only.

**Injected failure tests** for both: kill the server after each step, recover, and compare with a checksum of the expected state.

## 10. Transactions, triggers, snapshots and caches

- **Subtransactions** are generated bindings (02, section 5.3). **`aorta.transaction`**, section 6.
- **Snapshots**: `active_snapshot()? -> MvccSnapshot`, `push_latest()? -> SnapshotGuard` (linear). `register(s)?` returns a linear handle that may be held across `CommandCounterIncrement`. `active_snapshot` and `push_latest` give an `MvccSnapshot`, which every scan accepts: core never makes another kind active outside logical decoding, where these operations do not exist. `Xact.self_snapshot()` and other special kinds give a plain `Snapshot`, which a bitmap scan refuses. After a caught error and before its abort, the active snapshot can be the failed code's.
- **XIDs**: `current_xid()?`, `current_xid_if_any()`, and `FullXid` as `u64`. pgrx's `xid_to_64bit` computes the epoch itself; use `FullTransactionId` functions.

**Transaction callbacks.** pgrx registers one-shot closures at run time. Blood cannot store a closure, so callbacks are declared, and the data they need lives in per-transaction state:

```blood
@pg.on_xact(pre_commit)
pub fn flush() needs { aorta.Spi, Dirty } fails { aorta.Error } { .. }

@pg.on_xact(abort)
pub fn forget() needs { Dirty } { .. }

@pg.session(lifetime: "transaction")
pub service Dirty { fn set() -> aorta.Session<DirtySet>; }
```

Events: `pre_commit`, `commit`, `abort`, `prepare`, `pre_prepare`, the parallel variants, and `@pg.on_subxact(start | commit | abort | pre_commit)`. Section 2.2 limits what each may use. Subtransaction rollback of transaction-lifetime state is the author's job, helped by `save_on_subxact: true`, which clones the value at each level.

**`Session<T>`** is 02's per-backend state. This section adds invalidation and shorter lifetimes:

```blood
Cache.regions().with(rebuild) { r => r.lookup(oid) }?
Cache.regions().update(rebuild) { mut r => .. }?
```

- `rebuild` is a named function run when the state is absent or invalid.
- `@pg.session(invalidate: "relcache", "syscache:PROCOID", "setting:max_rows")` marks it stale. **The invalidation callback never touches the value.** It can fire inside any `table_open`, including one made while the value is borrowed; it only bumps a counter, checked at the next access.
- Lifetimes: `backend`, `transaction`, `portal`.
- Re-entry returns an error (section 2.4).

`@pg.on_relcache_inval` and `@pg.on_syscache_inval(cache)` exist for other needs. They are pure and may only call `aorta.atomic_note(..)` on declared counters.

**Triggers.** The first version has the boundary: 03, section 10.5. The typed parameter below is the next one.

```blood
@pg.trigger(name: "places_touch")
pub fn touch(cx: aorta.Context, t: aorta.Trigger) -> aorta.TriggerResult from { cx, t } needs { aorta.Mem } fails { aorta.Error } {
    let .Some(row) = t.new_row() else { return .Keep }
    .Replace(row.with(cx, "changed_at", pgapi.Backend.GetCurrentTransactionStartTimestamp())?)
}
```

*Illustrative; `with` is 03's tuple builder.*

- `t.op()`, `t.when()`, `t.level()` are enums. `t.relation() -> view Rel`, `t.old_row()`, `t.new_row()`, `t.args()`, `t.name()`, and the transition table names. Everything is anchored to the call.
- `.Keep` returns the row Postgres would use, `.Skip` returns NULL, `.Replace(tuple)` returns a new one. The wrapper ignores the result where Postgres does: `AFTER` and statement triggers. pgrx authors must return the right tuple themselves.
- Called outside the trigger manager, the wrapper raises `39P01` before entering Blood.
- `aorta.EventTrigger` has `event()`, `tag()`, and `commands()?` and `dropped()?` over SPI.

**Types the server supplies**, for 04's list: `Context` (first), `Trigger`, `EventTrigger`, `Worker`, `ParallelWorker`, `SupportRequest`, every hook argument and `Prev` type, `ForeignScan`, `CustomScan`, `PlanRel`, `RelPaths`, `SlotWriter`, `PluginOptions`, `DecodedTx`, `Change`, `PluginOut` and `WalRecord`.

**Resource owners.** Blood-owned resources are covered by `Held` state. For external resources, `cx.bind` ties state to a context (02, section 6.4). `ResourceOwnerDesc` exists only from 17; `RegisterResourceReleaseCallback` serves 15 and 16. Both are raw, tier P2.

**Syscache.** Generated: `pgapi.syscache.proc(oid)? -> Option<ProcTuple>` returns a linear handle over the cached tuple, released with `ReleaseSysCache`. Fixed columns are typed getters generated from `catalog/pg_*.h`; nullable and variable ones go through `SysCacheGetAttr`. Every catalog with a syscache gets one. pgrx has `pg_proc` only. Name and privilege lookups are the functions of `catalog/namespace.h`, `utils/lsyscache.h` and `utils/acl.h`, generated like the rest. Postgres 19 changed the cache identifier to an enum type, which 01 hides.

## 11. Scan providers and access methods

### 11.1 Common shape

Companions carry the C member's name and take its parameters, with ownership and nullability from the rules (07, section 5.5). The tables below use shorter names for groups of behavior; `begin` stands for `BeginForeignScan` or `BeginCustomScan`, `next` for the iterate callback, and so on. **They are not separate names an author can write.** Friendlier layers that merge callbacks, such as `estimate` for the three planner callbacks of an FDW, live in `examples/` as ordinary Blood over `pgapi`, where they can be copied and changed. `aorta` cannot hold them, because it sits below `pgapi`.

State is the annotated struct (2.5). The node argument is a `Ref` to the C node. `aorta.scan_cx(node)` lends the query context and `aorta.row_cx(node)` the per-tuple one.

**Plan-time data** must survive `copyObject` and be serialized to workers. The author writes a `@derive(bind.Pack)` struct; glue packs it into one `bytea` constant in `fdw_private` or `custom_private` and unpacks it at begin. The bytes start with the library's build id. A parallel worker can load a newer file than its leader (V7), and must then fail with a clear error instead of decoding another build's struct. pgrx authors build node lists by hand.

**Rows** are written to a `SlotWriter`: `out.put(1, value)?`, `out.null(2)`, `out.done()`. Glue clears the slot first and stores a virtual tuple after. By-reference values are allocated in `row_cx`.

### 11.2 Foreign data wrappers

| Companion | Required | Postgres callback |
|---|---|---|
| `estimate` | yes | `GetForeignRelSize`, `GetForeignPaths`, `GetForeignPlan` |
| `begin`, `next` | yes | `BeginForeignScan`, `IterateForeignScan` |
| `rescan` | default: drop and begin again | `ReScanForeignScan` |
| `end` | no | `EndForeignScan`. Not called on error; for reporting, not cleanup. |
| `explain` | no | `ExplainForeignScan` |
| `columns`, `insert`, `update`, `delete`, `modify_begin`, `modify_end` | no | the modify family; the rules require a consistent set |
| `analyze` | no | `AnalyzeForeignTable` |
| `import` | no | `ImportForeignSchema` |
| `parallel` group | no | section 12 |
| `validate_options` | no | the validator function |
| `batch_insert`, `truncate`, `async` group | no | tier P2 |
| join and upper pushdown, direct modify | raw | `GetForeignJoinPaths` and others, with `pgsys` arguments |

`estimate(rel: aorta.PlanRel) -> aorta.Estimate<P>` returns row count, width, costs, pushed-down conditions and the plan data. That covers most wrappers without touching a `Path`. 19 adds `ImportForeignStatistics`, exposed under `@pg.only(min: 19)`.

### 11.3 Custom scans

```blood
@pg.callbacks(CustomExecMethods, name: "geo_near", plan: "NearPlan")
pub struct Near { heap: Vec<Candidate>, at: u64 }
pub fn Near.BeginCustomScan(cx: aorta.Context, node: aorta.Ref<pgsys.CustomScanState>, eflags: i32, plan: NearPlan) -> Near ..
pub fn Near.ExecCustomScan(mut s: Near, node: aorta.Ref<pgsys.CustomScanState>, mut out: aorta.SlotWriter) -> bool ..

@pg.hook(set_rel_pathlist, after)
pub fn near_paths(h: pgapi.set_rel_pathlist) needs { pgapi.optimizer_pathnode } fails { aorta.Error } { .. }
```

One annotation covers the three custom-scan tables: Glue registers `CustomScanMethods`, builds the plan node and sets `custom_scan_tlist`. Paths are added from an ordinary pathlist hook. The other members are optional. Child plans are available as `scan.child(i).next()? -> Option<SlotRow>`. `slotOps` (from 16) defaults to virtual.

### 11.4 Index access methods

`@pg.callbacks(IndexAmRoutine, name: "geo_idx", build: "GeoBuild", scan: "GeoScan", vacuum: "GeoVacuum")`. The flags, such as `amcanorder`, come from the `config` companion (07, section 5.5). Three state structs, since build, scan and vacuum have different lifetimes. As above, the names in this table are groups of behavior, except `row`, which is Aorta's name for the build callback that C passes to `table_index_build_scan`:

| State | Companions |
|---|---|
| the AM | `insert`, `insert_cleanup` (17), `cost`, `options`, `validate`, `build_phase` |
| `build: "GeoBuild"` | `start(rel, heap)`, `row(mut b, tid, values)`, `finish(move b)` |
| `scan: "GeoScan"` | `begin`, `rescan(mut s, keys)`, `next(mut s) -> Option<Tid>`, `bitmap(mut s, mut out)`, `mark`, `restore` |
| `vacuum: "GeoVacuum"` | `start`, `delete(mut v, dead: DeadTids)`, `finish` |

- **Postgres drives the build.** `ambuild` calls `start`, parks the state, runs `table_index_build_scan`, which calls `row` for each tuple, then takes the state back for `finish`. While the scan runs, only `row` holds the state.
- `row` is entered once per tuple without a guard of its own. If that is too slow (API-P6), 02 and 03 decide how calls are batched.
- `DeadTids.filter(tids)` asks Postgres's callback about each TID.
- **Handler lifetime differs.** Before 19 Postgres `pfree`s the returned routine; in 19 it keeps the pointer (`InitIndexAmRoutine` in `relcache.c`). Glue returns a palloc'd copy on 15 to 18 and a static struct on 19.
- New in 18: `amcanhash`, `amconsistentequality`, `amconsistentordering`, `amgettreeheight`, strategy translation.
- Every page change goes through section 9.
- `insert` receives a borrowed `IndexInfo` and cannot pass it to another index.
- **A pin kept between calls** is stored apart from the parked state. `endscan` releases it. After an error Postgres releases it, and the reset callback, which has no release operation, only forgets it.

### 11.5 Table access methods

`@pg.callbacks(TableAmRoutine, name: "..")` works like the other tables: companions named after the members, guarded wrappers, parked state, the handler function, and the same rules for ownership and lenders. Signatures changed in every major (17 of them in 19), so authors use `@pg.only`. Members whose contract involves critical sections or buffer locks held across callbacks have rules that say so, and lend raw pointers where nothing safer is true.

A member that fills a slot and finds no row returns `None`, and glue returns false. Core's callers do not read the slot then. `relation_copy_data` gets its relation as `Rel<AccessExclusive>`, because its callers hold that lock, so it may flush it.

## 12. Parallelism and logical decoding

### Parallel scans

A provider opts in with `shared: "GeoShared"`, a type under the same rules as 7.1. Glue puts the build id and layout hash at the head of the DSM block, and a worker checks both before it attaches:

| Companion | When |
|---|---|
| `shared_init(s) -> GeoShared` | leader, DSM created |
| `shared_reset(s, sh)` | rescan |
| `attach(s, sh)` | each worker |
| `shutdown(mut s, sh)` | before the DSM goes away |

`scan.shared() -> Option<Locked<GeoShared>>` is `None` when Postgres runs a parallel plan without workers, which it may always do. After `shutdown` it is `None` again, and glue clears it, so `explain` and `end` cannot touch freed DSM. pgrx documents that hazard; here it is an `Option`.

Custom parallel jobs use `@pg.parallel pub fn work(p: aorta.ParallelWorker, sh: ..)` and `aorta.run_parallel(..)`, over `ParallelContext`. Tier P2.

Parallel workers load the library again. `Held` addresses are per process and must never be put in shared memory; the element-type rule in 7.1 refuses the type.

### Logical decoding

```blood
@pg.callbacks(OutputPluginCallbacks)
pub struct JsonOut { with_xids: bool, buf: str }
pub fn JsonOut.startup_cb(opts: aorta.PluginOptions, is_init: bool) -> JsonOut fails { aorta.Error } { .. }
pub fn JsonOut.change_cb(mut s: JsonOut, tx: aorta.Ref<pgsys.ReorderBufferTXN>, c: aorta.Change, mut out: aorta.PluginOut)
    needs { aorta.Mem, pgapi.utils_lsyscache } fails { aorta.Error } { .. }
```

Companions are the C members: `startup_cb`, `begin_cb`, `change_cb` and `commit_cb` are required here (Postgres itself lets `startup_cb` be absent; Aorta needs it to make the state), the rest optional. `PluginOptions`, `Change` and `PluginOut` are hand-written wrappers that the rule for this table names in place of the C parameters. `Change` lends `relation()`, `old()` and `new()` as rows. `out.text(..)` appends without an intermediate copy into the plugin's `StringInfo`; glue calls prepare and write once per callback.

Decoding uses a historic snapshot in which only catalogs can be read. The entry provides no `Spi`, `Storage` or transaction services beyond catalog reads, so a query there does not compile. One plugin per library, because Postgres looks up `_PG_output_plugin_init` by name.

## 13. Logging, trees and raw callbacks

**Logging.** `Log.debug` to `Log.warning`, plus `Log.at(level, ..).detail(..).hint(..).emit()`. `ERROR` is a `fails` value. For `FATAL`, 02 offers only the raw call. The addition here is `Error.fatal()`, a level the entry point raises after Blood returns, so defers run. A library log level below `log_min_messages` and `client_min_messages` is tested in a nothrow wrapper before the message is built: `Log.enabled(.Debug1)`.

**Interrupts and stack.** Generated: `CHECK_FOR_INTERRUPTS()?`, `check_stack_depth()?` (02, section 7).

**LISTEN and NOTIFY.** `aorta.notify(channel, payload)?`, `listen`, `unlisten`. The coalescing pattern from pgrx's `notify` example is `@pg.on_xact(pre_commit)` with transaction-local state.

**Trees.** Three things, the first two generated from the node model (01, section 6.5):

1. Views: `aorta.Ref<pgsys.Query>` and the like, anchored to the hook argument that lent them, with one accessor per field.
2. A closed enum for expressions, with a catch-all, since node types vary by major:

   ```blood
   pub enum Expr { Var { .. }, Const { .. }, Param { .. }, OpExpr { .. }, FuncExpr { .. }, BoolExpr { .. }, .., Other { tag: u32 } }
   ```
3. Walking: `aorta.walk(node) { e => .. }?`. The closure stays in Blood. `aorta` runs Postgres's `expression_tree_walker` with a Blood function as its callback, which collects the immediate children; then it recurses and checks the stack at each level. That covers every node type on every major, with no generated walker to maintain. A recursive function that forwards such a closure compiles (RAN, checked).

Rewriting works the same way: collect children, transform in Blood, then run `expression_tree_mutator` with a callback that substitutes the results in order (API-P9). Building nodes uses the generated functions of `nodes/makefuncs.h`. `nodeToString` and the `rewriteManip` functions are generated too.

Planner support functions are ordinary `@pg.fn` with `support: "name"` (04) and `@pg.support pub fn f(req: aorta.SupportRequest) -> Option<..>` here: `Simplify`, `Selectivity`, `Cost`, `Rows`, `IndexCondition`, `WFuncMonotonic`, `OptimizeWindowClause`, `ModifyInPlace` (each where the headers have it), and `InlineInFrom` from 19.

**Any other callback** is a layer for a service of `callbacks`, and `aorta` gives its address where the function wants it (07 section 5.5). `@pg.callback` exists only for the callbacks of memory contexts, which the runtime itself needs.

**Raw equivalents.** Every handle here converts: `r.addr()`, `conn.raw()`, and `aorta.Ref.mint(..)` under `std.Unsafe`. Nothing in this document hides a `pgsys` function (R4).

## 14. Parity with pgrx

Priority orders the hand-written work; it does not limit coverage, which R14 fixes. **P0** is what the five main examples need (functions and types, SPI with a set-returning function, an aggregate, a trigger, a hook with settings) and makes the first usable version, PLAN.md's M4. **P1** completes 1.0. **P2** follows 1.0, **P3** on demand. A feature that is only P2 or P3 here is still reachable through `pgapi` from the first release. "Owner" is the spec that designs it.

### Modules

| pgrx module | Aorta | Owner | Pri |
|---|---|---|---|
| `spi`, `client`, `cursor`, `query`, `tuple` | Section 3; stale results rejected at compile time; explicit read-only | 05 | P0 |
| `guc` | Section 4; enum, check functions; assign hooks replaced; scoped settings added | 05 | P0 |
| `bgworkers` | Section 6; checked names, typed payload | 05 | P1 |
| `callbacks` | Section 10; declared, not run-time closures | 05 | P1 |
| `lwlock` | Section 7.2; `dsm` and `scan` submodules become 7.1 and 12 | 05 | P1 |
| `shmem` | Section 7.1; DSM without preload from 17 | 05 | P1 |
| `atomics` | Section 7.3 | 05 | P1 |
| `spinlock` | `SpinCell` only; no guard, by design | 05 | P1 |
| `rel` | Generated; section 8 | 07 | P0 |
| `tupdesc`, `heap_tuple`, `htup` | Descriptor and slots here; tuple building and `HeapTuple` types | 05, 03 | P0 |
| `itemptr`, `xid` | `Tid`, `FullXid` | 05 | P1 |
| `namespace`, `wrappers` (`regtypein`) | Generated lookups | 07 | P1 |
| `nodes` | Section 13 | 05, 07 | P1 |
| `pg_catalog` (`pg_proc` only) | All syscache-backed catalogs, generated | 07, 01 | P1 |
| `interrupts`, `misc` | the generated `CHECK_FOR_INTERRUPTS`; hashing through `std.hash` | 05 | P0 |
| `trigger_support` | `aorta.Trigger`, section 10; event triggers added | 05 | P0 |
| `aggregate` | | 03, 04 | P0 |
| `iter` (SRFs) | `Rows<T>` sink | 03 | P0 |
| `datum`, `array`, `datetime`, `nullable`, `varlena`, `toast`, `stringinfo`, `enum_helper`, `inoutfuncs`, `list`, `layout`, `slice`, `ptr` | | 03 | P0 |
| `callconv`, `fcinfo`, `fn_call` | Glue; `aorta.call(..)` for dynamic calls | 03, 04 | P0 |
| `memcxt`, `memcx`, `palloc`, `pgbox` | `Context`; no `PgBox`, since raw pointers and anchors cover it | 02 | P0 |
| `pg_sys`, `ffi` | `pgsys` | 01 | P0 |

### Examples

What pgrx shows, and where Aorta has it. [`examples/`](../../examples/README.md) lists ours. Arrays with strings are in `tags`, `jsonb` in `patch`, and memory contexts in `skim`.

| pgrx example | How | Pri |
|---|---|---|
| `aggregate`, `generic_agg` | 03 and 04; generics need one declaration per SQL type | P0 |
| `arrays`, `bytea`, `strings` | 03; [`tags`](../../examples/tags), [`squeeze`](../../examples/squeeze) | P0 |
| `composite_type`, `datetime`, `json`, `numeric`, `range` | 03; [`patch`](../../examples/patch) has `jsonb` | P1 |
| `custom_types`, `operators`, `custom_sql` | 03 and 04 | P0 |
| `postgres_type_variants`, `schemas` | Dropped as examples: values of any type and `variadic` are in [the page on functions](../functions.md) | |
| `bad_ideas` | Dropped: the runtime's tests have traps and cancels, and nobody should copy the rest | |
| `benching` | Dropped as an example: `@pg.bench` is in [the page on tests](../testing.md) | |
| `bgworker` | Section 6 | P1 |
| `custom_libname`, `versioned_so`, `versioned_custom_libname_so`, `packaging`, `migration_fragments` | 06 and 04 | P1 |
| `errors`, `pgtrybuilder` | 02; `recover` by name | P0 |
| `hooks` | Section 5; no per-major copies of the hook | P0 |
| `memory_contexts` | 02; [`skim`](../../examples/skim) | P1 |
| `nostd` | Not applicable. | |
| `notify` | Section 13 and transaction-local state | P1 |
| `parallel_scan_lwlock` | Section 12; next version (API-17) | |
| `pglz_inspect` | Raw calls to `pglz_compress` through `pgsys`; SPI sampling | P1 |
| `pgthread` | Not supported: no Blood threads in a backend (00). The example's point, refusing Postgres calls from a thread, is met by `caps: []`. | |
| `rewrite_manip` | Section 13 | P1 |
| `shmem` | Section 7; `Ring` and `SharedMap` replace `heapless` | P1 |
| `spi`, `spi_srf` | Section 3 with 03's sink | P0 |
| `srf` | 03 | P0 |
| `subtrans_infos` | Dropped: raw calls to one subsystem, and `hits` has locks | |
| `triggers` | Section 10 | P0 |
| `wal_decoder` | Section 12 | P1 |

### Beyond pgrx

pgrx reaches these only through raw bindings. A search of `pgrx/src` and the examples finds no use of `IndexAmRoutine`, custom scans, generic WAL, DSA or dshash. The syscache is used internally, for `pg_proc`, enums and composite types. FDWs appear only as a hand-written example.

| Feature | Section | Pri |
|---|---|---|
| Every hook as a declaration | 5 | P0 |
| Entry points that limit capabilities | 2.2 | P0 |
| Foreign data wrappers | 11.2 | P1 |
| Custom scans | 11.3 | P1 |
| Buffers, pages, generic WAL | 8, 9 | P1 |
| Index access methods | 11.4 | P1 |
| Logical decoding | 12 | P1 |
| Backend caches with invalidation | 10 | P1 |
| Scoped settings | 4 | P1 |
| Table scans and writes with index maintenance | 8 | P1 |
| `dshash`, DSA, condition variables, `shm_mq` | 7.3 | P2 |
| Custom resource managers | 9 | P2 |
| EXPLAIN options and custom statistics kinds (18 and later) | raw first | P2 |
| Read streams | 8 | P2 |
| Parallel jobs | 12 | P2 |
| Table access methods | 11.5 | P1 through the generator; an example is P2 |

## 15. Interfaces needed from other specs

| ID | From | Need |
|---|---|---|
| N1 | 02 | Releases that do nothing after an error. **There** (2.5). |
| N2 | 02 | For a worker's loop: the generated `AbortCurrentTransaction`, restore the context, `aorta.discard`. **Ran** in [`callbacks`](https://github.com/eeeebbbbrrrr/aorta/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/api/callbacks). |
| N3 | 02 | `Error.log()`; an error level for `FATAL`; `CallbackSafe` extended with atomics and `set_latch`. |
| N4 | 03 | A cell reader that detoasts in a service operation and hands a **pure** conversion trait the borrowed bytes. A trait method cannot detoast. `SlotWriter`, `Rows` and row deforming use the same trait. |
| N5 | 04, 07 | Companion lookup, author services backed by C statics, hook wrappers, `_PG_init` ordering, vtable emission from 01's struct table, and error mapping for `service_wiring` in glue. |
| N6 | 01 | Per major: hook and callback typedefs, vtable structs with member order, syscache identifiers and catalog columns, node tags, nothrow classification of `SetLatch` and `pg_atomic_*`. |
| N7 | 06 | A test cluster option for preload, a two-server mode for decoding and recovery, crash-and-recover support, and the installed library name. |

## 16. Conflicts with the architecture, settled

The list stays for its evidence. Items 2 and 3 were about frames that C kept; 02 no longer has them.

1. **Section 3.5, step 3.** "While the nest level is above `nest_level`, call `RollbackAndReleaseCurrentSubTransaction`" is wrong when the frame was entered outside a transaction. A worker that traps inside its own transaction dies with `FATAL: ... unexpected state STARTED` (RAN, all majors). 02 stops at level 1 and lets process exit abort. Calling `AbortCurrentTransaction` when `nest_level` is 0 also works (RAN).
2. **Section 3.4.** `aborted` holds "the current transaction nest level", with 0 meaning not aborted. Outside a transaction the level is 0, so an error in a worker loop, `ClientAuthentication` or `_PG_init` would not mark the frame. Now an error waits whatever the level is.
3. **Section 3.3, step 2.** The catch path must also restore the interrupt holdoff counts. Without it, releasing an LWLock in `defer` aborts an assert-enabled server (RAN). Now that release does nothing.
4. **Section 6.4, step 4.** `aorta.FromDatum` as a trait cannot detoast or allocate, because trait methods cannot declare `needs` (RAN). See N4.
5. **Section 4.3.** Anchored values cannot be stored in callback state (RAN, checked). A state keeps the `str` or the bytes (02, section 6.4).
6. **Section 9** assigns SRFs to 05. This document leaves them to 03, following its own brief. Triggers are in section 10.

For 00's upstream list: **U6**, a public `MutPtr.view_mut(len)`; **U7**, address-based atomics under `std.Unsafe`. U8 is withdrawn, since `Held` replaced the box.

A15 is answered: anchors hold through `let .Some(x) = .. else`, `Vec`, `Map`, enum payloads and closures. Two holes in Blood remain; 00 section 4.3 lists them.

## 17. Probes

The programs tried designs for the next version (M8) and are deleted. [The last commit that had them](https://github.com/eeeebbbbrrrr/aorta/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/api) keeps them, with their controls.

Done, Blood 0.0.19, macOS arm64:

| ID | Question | Result |
|---|---|---|
| API-P1 | Can a Blood value with owned fields live behind a C handle, survive failures and traps, and be freed? | RAN, dev and release: yes, with the put-then-drop step. 300,000 clean and 200,000 trapping cycles. 65,535 slots. Control: without that step no trapped state can be dropped and the table fills. `state` |
| API-P2 | Do a chained hook, an FDW with boxed state, an LWLock guard and a worker behave under error, author failure and trap? | RAN on 15.19 to 19rc1, dev and release: yes, identical output. `auto_explain` was loaded on either side of the hook and saw exactly the queries that ran. Negative control: state freed in `EndForeignScan`, one state left after an error. Two older controls tested C that is gone. `callbacks`, `spi` |
| API-P3 | Does the checker enforce the lifetimes in sections 3, 5, 7 and 8? | RAN (checked): all 16 wrong programs over stub services and 5 over a working SPI package rejected with the expected code; the correct ones accepted. One limit found: `mut` alone does not end borrows (section 1). `lifetimes`, `spi`. RULES-P7 (07, section 9) adds slots as lenders, bitmap scans, `IndexInfo` and buffers |
| API-P4 | Can a trait method use services? | RAN: no, `old_syntax`, "traits are strictly pure". `lifetimes` |
| API-P5 | Can a mutable slice be minted from an address? | RAN: no, `cannot_mutate_immutable_borrow`. `MutPtr` read and write work, and `mut` export parameters work. `lifetimes`, `state` |

Open:

| ID | Question | Smallest program | Expected | Fallback |
|---|---|---|---|---|
| API-P6 | What does a callback with parked state cost per row? | API-P2's FDW over 10 million rows against a C one | under 100 ns extra | batch rows across the boundary |
| API-P7 | Does parked state work in parallel workers and with DSM shutdown? | The FDW with `shared`, four workers, `LIMIT` | correct counts, no access after shutdown | parallel support raw only |
| API-P8 | Can Blood run in the startup process and in every standby? | A resource manager whose `redo` counts; crash and recover | same count | redo in C only |
| API-P9 | Do walker and mutator visit children in the same order for all node types? | Collect, replace with copies, compare with `equal()` over the regression suite's queries | always equal | generate a mutator per node type |
| API-P10 | Do all P2 results hold on Linux x86-64 and arm64? **Yes** (RAN, the examples and `tool/bindgen/tests`) | API-P1 to P3 there | same | as 00's A11 |
| API-P11 | Does an `around` hook on `ExecutorRun` survive deep nesting and cancel? | Recursive PL/pgSQL with `statement_timeout` | clean cancel, no crash | remove `around` for `ExecutorRun` |
| API-P12 | Does a struct passed `mut` from C to an export see concurrent changes correctly under a lock? | Two backends, 10 million increments each | exact total | value copies only |
| API-P13 | Does parked state behave when a library is loaded by two extensions' backends with nested scans? | Two libraries, one scan inside the other | independent | document one library |

## 18. Test strategy

- **Failure matrix.** Every entry kind, `finally` and `emit_log` included, is run with success, author failure, Postgres error, trap, cancel and `LIMIT`, directly and inside a PL/pgSQL handler, on assert builds. After each: no live states, no held locks or pins, holdoff count 0, same backend answers. Generated from the entry table, so a new kind cannot skip it.
- **Rejection suite.** API-P3's programs, with expected codes (00, AR-9).
- **Capability suite.** For each row of 2.2, a function needing a forbidden service must fail to build.
- **Chaining.** Loaded before and after `pg_stat_statements` and `auto_explain`, with their results unchanged.
- **Concurrency.** `pgbench` on shared counters, maps and rings, with exact totals; TAP-style tests for latches and conditions.
- **Recovery.** `wal_consistency_checking`, crash after each WAL step, standby comparison.
- **Access methods.** An index AM answers the same queries as a sequential scan on random data, plus `amvalidate` and vacuum.
- **Without a server.** Author services replaced by test layers.

## 19. Work items

The generated parts are RULES items in 07. IDs that covered them keep their numbers and now hold only the hand-written remainder.

| ID | Work | Depends on | Accepted when |
|---|---|---|---|
| API-1 | Move API-P1 to P5 into `probes/` | AR-1 | one command reproduces them, with negative controls |
| API-2 | Failures of entries with state | RUNTIME-W7, TOOLING-11 | **done** without a harness: failures and traps in entries with state are tested in `traps`, `keeping`, `states` and `crossing` of [`runtime/tests`](../../runtime/tests/), and 100,000 values are each dropped once |
| API-3 | Glue for callback tables | CODEGEN-W5, RULES-W7 | **done** as layers, in place of companions: a misspelled hook, a table with a member missing and a state of the wrong type are told at the author's line ([`wrong`](../../tool/testing/live/wrong/)) |
| API-4 | SPI: queries with typed parameters, typed columns, statements that write | RUNTIME-W5, TYPES-W4 | **done**: the programs of the section 3 table that concern rows are refused, each for its reason; insert then count is right in a volatile function; `survey`, `expire` and `attempt` use it without `pgsys.Raw` for their queries |
| API-4b | The rest of SPI: plans, also kept ones, cursors, results with columns known only at run time, transition tables, commit in procedures | API-4 | **done**: each function of `spi.h` has something that covers it, or a reason; a kept plan survives drop and recreate of its type; rows of an earlier batch, or from before a commit, are refused when compiling |
| API-5 | Settings **Done** | CODEGEN-W5 | all types against `pg_settings`, contexts, check functions and `with_setting`; survives a failed load, the postmaster and parallel worker startup (`runtime/tests/src/settings.blood`) |
| API-6 | Hooks | RULES-W6, RUNTIME-W9 | **done**, with one form in place of four modes: a layer calls `h.next()` or `h.skip()`. `tool/bindgen/tests` has a layer for each hook, from one source for five majors. Two libraries in one session are RUNTIME-W13 |
| API-7 | Triggers first; then workers, `transaction`, latches | CODEGEN-W5, RUNTIME-W6, TYPES-W7 | a worker recovers from 10,000 failed transactions without growth; restart after a trap; `triggers` example passes |
| API-8 | `SlotWriter`, page locks and views, row writes, WAL record insertion | RULES-W5, TYPES-W7 | a page-writing example passes the recovery suite; row writes keep indexes and constraints right |
| API-9 | Shared memory, LWLocks, atomics, `SpinCell`, `Ring` | RUNTIME-W6, CODEGEN-W5 | exact totals under `pgbench`; works without preload on 17 and later |
| API-10 | Transaction callbacks, `Session` lifetimes, invalidation fan-out | API-2, RUNTIME-W9 | a cache is rebuilt after `ALTER TABLE` in another session; invalidation during a borrow is safe |
| API-11 | Syscache rules and typed getters | RULES-W5 | every syscache-backed catalog readable on every major |
| API-12 | Trees: `Expr`, `walk`, `rewrite`, support functions | RULES-W5, API-P9 | walk visits what the C walker visits over the regression queries |
| API-13 | Foreign data wrappers: plan-data packing, example with friendlier names | API-3, API-2, API-8 | scan, modify, analyze and import example; failure matrix |
| API-14 | Custom scans: plan-data packing, example | API-13, API-12 | example node with EXPLAIN, rescan and a child plan |
| API-15 | Index access method: build driver, example | API-8, API-3 | example index passes the access method suite on every major |
| API-16 | Logical decoding | API-3 | `wal_decoder` parity; an SPI call in a decoder fails to build |
| API-17 | Parallel scans | API-9, API-13, API-P7 | `parallel_scan_lwlock` parity |
| API-18 | `dshash`, DSA, conditions, `shm_mq`, `ParallelContext` | API-9 | stress tests |
| API-19 | Custom resource managers | API-8, API-P8 | recovery and standby suites |
| API-20 | Table AM example | API-3 | a trivial in-memory table AM runs on every major |
| API-21 | Callbacks that are passed to a function | API-3 | **done**: every function pointer type that Postgres calls is a service that a layer fulfills (07 section 5.5, [`callbacks.blood`](../../tool/bindgen/tests/src/callbacks.blood)) |
| API-22 | The pgrx examples of section 14 that need no safe API of the next version | API-6, TYPES-W11, RULES-W10 | **done**: [`tags`](../../examples/tags), [`patch`](../../examples/patch) and [`skim`](../../examples/skim) pass on five majors. What was dropped is in section 14 |
| API-23 | Infer callback contracts: for every hook, callback table member and function pointer that Postgres calls, what it guarantees (NULL, how long an argument lives, transaction, memory context) and what it expects back (ownership of the result, whether an error may be raised, whether the previous hook must run) | RULES-W13 | **done**: graded and measured on five majors (07 section 4.4); a callback that breaks its contract does not compile ([`refused.blood`](../../tool/bindgen/tests/programs/refused.blood)) |

## 20. Risks

| Risk | Response |
|---|---|
| Moving a value by its bytes, which `Held` needs, is undocumented | One file; a conformance probe (TYPES-P2). Fallback: `std.hot` boxes, with their limit |
| A trap in state leaks the state's memory | Counted per backend (00); a scan is poisoned, not reused |
| Companion names feel magic | They are Postgres's own names; near-miss warnings, `aorta expand` shows the glue |
| Deep safe APIs lag new majors | Raw access and `@pg.callback` always work first |
| Locks held through a trap leave half-updated data | `update` stores once; document multi-step updates |
| The scope is large | Tiers in section 14; P2 and P3 do not block a release |
