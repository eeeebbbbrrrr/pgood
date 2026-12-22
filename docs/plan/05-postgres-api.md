# 05. Postgres API

The safe server API beyond data types: SPI, settings, hooks, triggers, workers, shared memory, relations, WAL, transactions, access methods, scan providers, decoding and planner trees. Follows [00-architecture.md](00-architecture.md) and uses the frames, shim classes, state boxes and no-throw wrapper of [02-runtime-safety.md](02-runtime-safety.md). Data conversion, SRFs and aggregates belong to 03; annotations and SQL to 04; errors and contexts to 02.

**Evidence.** Blood 0.0.19, source at commit `ffbc467`; pgrx 0.20.1; Postgres 15.19, 16.15, 17.11, 18.6 and 19rc1, all assert-enabled, macOS arm64. Linux untested. RAN, VERIFIED and ASSUMED mean what they mean in 00. RAN results marked "checked" were type-checked only. Probe IDs are in [section 17](#17-probes). Snippets marked *illustrative* have not been compiled.

## 0. Decisions

| # | Decision | Why |
|---|---|---|
| 1 | Anything that is a C static (a setting, a shared struct, a cached plan, backend state) is an **author service** whose layer glue supplies. | Blood has no mutable globals; this extends 00's `Settings`. |
| 2 | Callback tables (FDW, index AM, custom scan, decoder) are **companion functions on an annotated state struct**, found by name. | Trait methods cannot declare `needs` (API-P4). An absent function becomes a NULL slot, which Postgres gives meaning to. |
| 3 | State that lives across callbacks is a Blood value in 02's `std.hot` box, freed by a memory context callback. | Owns `Vec` and `str`; survives errors and traps (API-P1, API-P2). |
| 4 | **Each entry point provides only the services valid there.** A decoder cannot run SPI; an abort callback cannot touch relations. | A compile error instead of a crash. pgrx has no equivalent. |
| 5 | Hooks default to `before` or `after`. The C wrapper calls the rest of the chain with no Blood frame live. | No `PG_TRY` around a whole query, no missed chain call. |
| 6 | Postgres handles are `linear`; what they lend is anchored. | Use after close, a stale slot row and a forgotten release do not compile (API-P3). |
| 7 | Generated `_PG_init` runs no Blood unless the author asks. | Less to go wrong in the postmaster. 02 closed 00's A14 for macOS only. |
| 8 | Shared memory is read and written by value, or in place through a named function. | A slice minted from an address is read-only (API-P5). |
| 9 | Table access methods get generated wrappers and raw signatures, not a safe API. | 44 or 45 callbacks, some of which change in every major. |

## 1. Findings that shape the design

| Finding | Status | Consequence |
|---|---|---|
| Traits are "strictly pure": a method cannot declare `needs`. No associated types. No generic service operations. | RAN; `compiler/resolve/items.blood` | Decision 2. Generic helpers are free functions over plain operations. |
| `std.hot.try_box_new` returns a `u64` handle to an owned value, checked for type, staleness and re-entry. | RAN | Decision 3. |
| A trap inside a `with_box_mut` closure leaves the box *taken*. `try_box_drop` then fails. Putting an empty value back and dropping works. | RAN: 200,000 trap-and-drop cycles; the table has 65,534 usable slots | Section 2.4. Without this, each trap would lose a slot forever. |
| A box may not hold views, slices or closures, and dropping one needs `Discard`, so no `linear` fields. | RAN, checked | State keeps raw or kept handles, not `Text` or `Rel`. |
| A boxed value made before `fork` works in the child and is private to it. | RAN on macOS | Agrees with 02, section 10.1. |
| `ereport(ERROR)` zeroes `InterruptHoldoffCount` before the jump. `LWLockRelease` then asserts, or in a release build underflows and blocks interrupts. | VERIFIED `errfinish` in `elog.c`; RAN: backend aborts in `lwlock.c` without a fix | The catch path must restore the count. pgrx skips the release instead (`release_unless_elog_unwinding`). |
| Outside a transaction the nest level is 0. | VERIFIED `TopTransactionStateData` in `xact.c` | "Aborted level, or 0" cannot mark such a frame. See [Conflicts](#16-conflicts-with-the-architecture). |
| `RollbackAndReleaseCurrentSubTransaction` on a top-level transaction is `FATAL`. | RAN on all five majors | A worker that traps inside its own transaction needs a different cleanup. |
| A function needing a service its root does not provide is refused with `service_wiring`. | RAN, checked | Decision 4. |

One test extension covered an `ExecutorStart` hook, a foreign data wrapper, an LWLock-guarded struct and a background worker, chained with `auto_explain`. Each was made to raise, to propagate a Postgres error, and to trap. Output was identical on all five majors in dev and release builds (API-P2).

## 2. Shared machinery

### 2.1 Services

00 allows a new service when an author would plausibly fake it, or a reader needs to see it. 02 adds `Proc`. I add four, all in `pgood.Backend`:

| Service | Covers |
|---|---|
| `Storage` | relations, scans, slots, buffers, generic WAL |
| `Ipc` | locks, latches, atomics, DSM, worker handles |
| `Catalog` | syscache, name lookup, privileges |
| `Tree` | reading and building node trees |

Two are **not** in `Backend`, because they are valid only at some roots:

| Service | Provided to |
|---|---|
| `TopXact` | worker mains: start and commit top-level transactions |
| `ProcXact` | functions called by `CALL` in a non-atomic context: commit and roll back |

`needs { pgood.TopXact }` in an SQL function is a compile error, where C gives a runtime failure.

### 2.2 What each entry provides

| Entry | Mem, Log | Catalog | Spi, Storage, Xact, Tree | Ipc | Extra |
|---|---|---|---|---|---|
| SQL function, trigger, FDW, AM, custom scan | yes | yes | yes | yes | |
| Executor, planner, utility hooks | yes | yes | yes | yes | |
| `ClientAuthentication`, `emit_log` | yes | no | no | atomics | |
| Setting check | no | no | no | no | pure Blood |
| Transaction: pre-commit | yes | yes | yes | yes | |
| Transaction: commit, abort | Log only | no | no | atomics, `set_latch` | 02's `CallbackSafe` |
| Cache invalidation | no | no | no | no | pure Blood |
| Logical decoding | yes | yes | no | yes | `Decode` |
| Worker main | yes | in `transaction` | in `transaction` | yes | `TopXact` |
| WAL redo | yes | no | no | no | `Redo` |

`Catalog` and `Spi` are provided to a worker's root, since the closure passed to `transaction` runs in that frame. Using them outside a transaction is therefore a runtime error from the shim ("no transaction in progress"), not a compile error. The author's own services (2.3) are provided everywhere. A package holding `pgsys.Raw` bypasses the whole table.

### 2.3 C statics as author services

```blood
@pg.shared
pub service Shared {
    fn totals() -> pgood.Locked<Stats>;
    fn hits() -> pgood.AtomicU64;
}
@pg.session
pub service Cache { fn regions() -> pgood.Session<Regions>; }
@pg.plans
pub service Plans {
    @pg.plan("select id, name from places where id = $$1", "int8")
    fn by_id() -> pgood.StaticPlan;
}
```

For each operation glue emits one C static and a layer returning a handle to it. Handles are `Copy` structs with private fields. A `blood test` provides its own layer, so logic over shared state is tested without a server. A generic handle returned from a glue layer compiled, and a test using a fake lock passed (API-P3).

`$` starts interpolation in a Blood string, so a parameter is written `$$1`. That is easy to get wrong, so the generator rejects interpolation in `@pg.plan`, and `pgood check` warns when an SQL literal passed to `query` or `run` interpolates a value.

### 2.4 State across callbacks

02 defines the box, its context callback and `Bound<T>`. FDWs, access methods, custom scans and decoders all use `Bound<T>`; this section adds what they need on top.

Glue stores `Slot<T> { v: Vec<T> }`, not `T`. The box moves its value out and back on every borrow; the `Vec` makes that 24 bytes whatever `T` is, and gives an empty value to restore a poisoned box.

```blood
@export("geo_scan_next") pub fn next(h: u64, scan: u64, mut more: bool) -> i32 {
    provide { std.Unsafe, pgsys.Shim } { provide { pgood.Backend } {
        let r = std.hot.try_with_box_mut<Slot<Places>, Result<bool, pgood.Error>>(h) { mut s => (try geo.Places.next(mut s.v[0], ..)) }
        ..                              // Ok, author's failure, or None: "state unusable"
    } }
}
@export("geo_scan_drop") pub fn drop(h: u64) -> bool {
    if std.hot.try_box_drop<Slot<Places>>(h) { return true }
    let _ = std.hot.try_box_put<Slot<Places>>(h, Slot { v: [] })
    std.hot.try_box_drop<Slot<Places>>(h)
}
```

Lifecycle, as run in API-P2:

1. The C wrapper allocates 02's `PgoodBound` in the context that defines the lifetime.
2. Normal end, error, trap and `LIMIT` all end in that context's reset, which drops the box. After 35,000 traps mid-scan the live count was 0.
3. After a trap the state is poisoned. Another callback gets SQLSTATE `XX000`, "state unusable after an earlier failure".
4. Re-entering the same state is refused, not undefined: the borrow returns `None`.

Step 2 improves on 02, which leaves the slot checked out for good after a trap. The put-then-drop order frees it.

Costs: two moves of 24 bytes and a few atomic operations per callback. The limit is about 65,000 live states per backend; exhaustion is SQLSTATE `53000`, never a trap. A trap leaks what the taken value owned.

**What state may hold.** Owned Blood data, `Copy` data, raw pointers and `pgood.Kept<T>`. It may not hold `Text`, `Rel` or anything else with an anchor. `Kept<T>` is a `Copy` pair of context address and datum: `cx.keep(move t) -> Kept<Text>`, `k.view(cx)? -> Text from { cx }`. The second fails if `cx` is not the same context. I ask 02 to own it (N3).

### 2.5 Companion functions

```blood
@pg.fdw(name: "places_fdw")
pub struct Places { at: u64, names: Vec<str> }

pub fn Places.begin(cx: pgood.Context, scan: pgood.ForeignScan) -> Places needs { pgood.Backend } fails { pgood.Error } { .. }
pub fn Places.next(mut s: Places, scan: pgood.ForeignScan, mut out: pgood.SlotWriter) -> bool needs { pgood.Backend } fails { pgood.Error } { .. }
```

Rules for the generator (04):

- It looks for `pub fn <Struct>.<name>` in the same namespace, for a fixed list of names per annotation.
- Missing and required: an error at the annotation. Missing and optional: a NULL slot.
- A near miss (`Places.nxt`) is a warning, since the function would silently never run.
- A wrong type surfaces when Blood checks glue; 04 maps it to the author's function.
- `needs` may be any subset of what the entry provides (2.2).

| Alternative | Verdict |
|---|---|
| A trait with default methods | Impossible for anything that touches Postgres (API-P4). Defaults also cannot say "absent". |
| A service and layer per provider | Works, but every operation is written twice and state becomes a parameter anyway. |
| One annotation per function | Same power, noisier. |

### 2.6 Release in an aborted frame

00 makes guarded shims fail at once in an aborted frame. Releases run in `defer`, so each needs a stated behavior, using 02's shim classes:

| Release | Class | In an aborted frame |
|---|---|---|
| Relation, snapshot, syscache tuple, buffer lock and pin | cleanup | Released |
| SPI connection, cursor, scan | guarded | Skipped. The failed call may have left the executor half-way; transaction abort cleans up. |
| LWLock | cleanup | Released, if `LWLockHeldByMe`. Needs the restored holdoff count. |
| Memory context | cleanup | Deleted |
| Blood values | none | Freed by scope |

Release operations are infallible in Blood's type system, so they can be used in `defer`. If one fails in a healthy frame, the shim marks the frame aborted and the wrapper raises it.

**LWLocks and `subxact` do not mix.** Subtransaction abort calls `LWLockReleaseAll` (VERIFIED, `AbortSubTransaction` in `xact.c`), which releases locks taken *before* the subtransaction too. A guard held outside would then protect nothing. So the shims count held guards, and `subxact` fails with `XX000` while any is held.

### 2.7 Callbacks that must not throw

Commit, abort, invalidation, exit and setting-check callbacks use 02's no-throw wrapper. An error after commit is a `PANIC` in Postgres (`AbortTransaction`, "already committed"). 02 reports a failure or trap there at `WARNING` and drops it. The author's function may not declare `fails`.

### 2.8 Generated `_PG_init`

02 owns the template and its stage bits, since `_PG_init` can run twice. The stages, in order: preload check; settings, then `MarkGUCPrefixReserved`; the author's `@pg.init` function, if any; shared memory requests; resource managers; custom scan registration; static workers; transaction and invalidation callbacks; hooks last.

`@pg.extension(preload: "required")` makes loading outside `shared_preload_libraries` an `ERROR` with a hint. It is implied by static workers, resource managers and, on 15 and 16, shared memory. `@pg.init` runs through the standard wrapper and may run in the postmaster, so on Linux its use there waits for RUNTIME-P12.

One library registers one relcache callback, one syscache callback per cache and one transaction callback, and fans out in C. Postgres allows only 10 relcache callbacks per backend (`MAX_RELCACHE_CALLBACKS` in `inval.c`) and has no way to unregister them.

## 3. SPI

```blood
pub linear struct SpiConn { .. }
pub struct Rows   { .., priv conn: view SpiConn }
pub struct Row    { .., priv rows: view Rows }
pub linear struct Cursor { .., priv conn: view SpiConn }
pub linear struct Plan   { .., priv conn: view SpiConn }
pub struct Batch  { .., priv cur: view Cursor }

pub fn Spi.connect() -> SpiConn fails { Error }                                   // service operations
pub fn Spi.finish(move c: SpiConn)

pub fn SpiConn.query(c: SpiConn, sql: str, args: [Arg]) -> Rows from { c } ..     // read_only = true
pub fn SpiConn.run(mut c: SpiConn, sql: str, args: [Arg]) -> Rows from { c } ..   // read_only = false
pub fn SpiConn.prepare(c: SpiConn, sql: str, types: [pgsys.Oid]) -> Plan from { c } ..
pub fn SpiConn.query_plan(c: SpiConn, p: Plan, args: [Arg]) -> Rows from { c } ..
pub fn SpiConn.open(c: SpiConn, sql: str, args: [Arg]) -> Cursor from { c } ..
pub fn SpiConn.find(c: SpiConn, name: str) -> Option<Cursor> from { c } ..

pub fn Rows.len(r: Rows) -> u64
pub fn Rows.row(r: Rows, i: u64) -> Row from { r }
pub fn Row.get<T: pgood.FromCell>(r: Row, col: u32) -> Option<T> .. fails { Error }
pub fn Row.text(r: Row, col: u32) -> Option<Text> from { r } ..
pub fn Text.copy_to(t: Text, cx: Context) -> Text from { cx } ..
pub fn Cursor.fetch(mut c: Cursor, n: i64) -> Batch from { c } ..
pub fn Cursor.detach(move c: Cursor) -> str                                       // keeps the portal open
```

All of these `needs { Spi }` and `fails { Error }` unless they only read a handle. Convenience forms, as free functions because service operations cannot be generic: `pgood.query_one<T>(sql, args)? -> Option<T>`, `query_two`, `query_three`, `run(sql, args)? -> u64`, `explain(sql, args)?`, and `pgood.spi() { c => .. }?`. `Spi.get_i64` in 00 becomes `query_one<i64>`; the name can stay as an alias.

```blood
@pg.fn(name: "geo_names", stable)
pub fn names(cx: pgood.Context, min_id: i64) -> Vec<pgood.Text> from { cx } needs { pgood.Backend } fails { pgood.Error } {
    let c = pgood.Spi.connect()?
    defer pgood.Spi.finish(move c)
    let rows = c.query("select name from places where id >= $$1", [pgood.arg(min_id)])?
    let out: Vec<pgood.Text> = []
    for i in 0..rows.len() { if rows.row(i).text(1)? is .Some(t) { out.push(t.copy_to(cx)?) } }
    out
}
```

*A stub of this shape passed the checker.* The checker rejects (API-P3):

| Program | Code |
|---|---|
| Return or read `Rows` after `finish` | `live_view` |
| Read batch 1 after fetching batch 2 | `live_view` |
| Finish the connection with a cursor open | `live_view` |
| Forget `finish` | `linear_not_consumed` |
| Push a `Row` into an outer `Vec` from inside `pgood.spi` | `view_escapes` |

Decisions:

- **Read-only is explicit.** pgrx derives SPI's `read_only` from whether the transaction already has an XID (`Spi::is_xact_still_immutable`), so the same `select` sees different snapshots depending on earlier writes. Here `query` always uses the active snapshot and `run` always takes a new one. The generator warns when a `stable` or `immutable` function reaches `run` directly in its body.
- **`fetch` frees the previous batch.** That is safe because the type system proves nobody holds it. pgrx keeps every batch until the connection closes.
- **Arguments carry their type.** `pgood.arg(x)` yields OID, datum and null flag. `pgood.null_of<T>()` gives a typed null.
- **Copy cost.** A by-value column is a load. `Row.text` borrows from the SPI tuple table with no copy unless the value is toasted or compressed (03). Returning it needs one copy, because SPI frees its memory at `finish`.
- **Tuple conversion is batched.** `rows.columns(..)` deforms a whole row in one guard (03's batched reader).
- **Static plans.** `Plans.by_id()` prepares on first use, calls `SPI_keepplan` and caches the pointer in its C static. Postgres revalidates it. This removes pgrx's `OwnedPreparedStatement` in a thread-local.
- **Triggers.** `c.with_transition_tables(trigger)?` calls `SPI_register_trigger_data`.
- **Commit in procedures.** `ProcXact.commit(mut c: SpiConn)` takes the connection `mut`, so rows and cursors from before the commit are rejected.
- **Quoting.** `pgood.quote_ident`, `quote_literal` and `quote_qualified` are Blood functions returning owned `str`, tested against Postgres's own.

## 4. Settings

00 fixes `@pg.settings` and `@pg.guc`. Full attribute set:

| Attribute | Values |
|---|---|
| `default`, `min`, `max` | constants |
| `context` | `userset` (default), `suset`, `sighup`, `postmaster`, `backend`, `su_backend`, `internal` |
| `unit` | `kb`, `mb`, `blocks`, `xblocks`, `byte`, `ms`, `s`, `min` |
| `flags` | `no_show_all`, `superuser_only`, `not_in_sample`, `explain`, `report`, `list_input`, `runtime_computed`, `disallow_in_file` |
| `check` | name of a pure function |
| `doc`, `long_doc` | text |

Types: `bool`, `i32`, `f64`, `str`, and a fieldless enum with `@pg.guc_enum`. Reading a scalar is one load. **A string returns an owned `str`, one copy**, because a nested `SET` can free the C string while a view is alive.

```blood
priv fn check_dir(v: str) -> Result<(), pgood.GucReject> {
    if v.starts_with("/") { .Ok(()) } else { .Err(pgood.GucReject.new("must be an absolute path").hint("Use a full path.")) }
}
```

- Check functions are pure: they run in the postmaster, in parallel worker startup and outside transactions. They become `GUC_check_errmsg` and friends. A trap means "rejected".
- **No assign hooks.** They must not fail and run during abort. Instead the C assign hook bumps a counter, and `pgood.Session` state declared with `depends: "max_rows"` is rebuilt on next use. Authors who need the hook use `@pg.callback` (section 13).
- **Scoped changes**: `pgood.with_settings([("work_mem", "64MB")]) { .. }?` uses `NewGUCNestLevel` and `AtEOXact_GUC`. `pgood.set_setting(name, value, .Transaction)?` is a guarded `set_config_option`. pgrx has neither.

## 5. Hooks

```blood
@pg.hook(post_parse_analyze, before)
pub fn need_where(h: pgood.PostParseAnalyze) needs { pgood.Backend } fails { pgood.Error } {
    let q = h.query()
    if q.command() == .Delete && !q.has_where()? {
        fail pgood.Error.new(pgood.FEATURE_NOT_SUPPORTED, "DELETE needs a WHERE clause")
    }
}

@pg.hook(planner, around)
pub fn plan(h: pgood.Planner, move prev: pgood.PlannerPrev) -> pgood.PlannedStmt from { h } needs { pgood.Backend } fails { pgood.Error } {
    prev.call(h)?
}
```

*Illustrative.*

| Mode | Order | Cost | Use |
|---|---|---|---|
| `before` | Blood, then C calls the chain | one entry | checks, setup |
| `after` | C calls the chain, then Blood | one entry | logging, plan edits. The result is passed `mut`. |
| `finally` | as `after`, and also on error, with C's `PG_FINALLY` | a `sigsetjmp` | timers |
| `around` | Blood calls `prev.call` | a guard around the rest of the chain | replacement, retries |

- `prev` is moved into `call`, so calling it twice is `use_after_move` (API-P3). It is not `linear`: raising an error or replacing `planner` outright is legitimate. Returning success without calling it is a `WARNING` in assert builds for hooks where that breaks the server: all four executor hooks, `ProcessUtility`, `object_access`.
- "The chain" is the previous hook, else the `standard_` function. `Prev` is one type per hook, not `Prev<T>`: argument and result types differ, and Blood has no associated types to express that.
- `around` in `ExecutorRun` puts a Blood frame under the whole query. Traps and errors still work, but `before` and `after` are cheaper and are what the documentation shows first.
- **Nesting counters.** A `defer` that decrements a depth counter is skipped by a trap. `h.depth()` reads a counter kept by the C wrapper instead.

**Versions.** The argument is one struct per hook with accessors, so signatures that changed do not reach the author. New arguments are `Option`.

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

Coverage: safe argument structs for `planner`, `post_parse_analyze`, the executor hooks, `ProcessUtility`, `object_access`, `set_rel_pathlist`, `set_join_pathlist`, `create_upper_paths`, the relation-info alias, `emit_log`, `ClientAuthentication`, `check_password`, the EXPLAIN hooks and row security. All others work with raw arguments through the same generator. `shmem_request` and `shmem_startup` are not exposed; section 7 replaces them.

`emit_log` needs care: the wrapper disables itself while running, since anything it logs would recurse.

## 6. Background workers

```blood
@pg.worker(name: "geo refresher", database: "postgres", stop: "graceful", restart_seconds: 10)
pub fn refresher(w: pgood.Worker) needs { pgood.Backend, pgood.TopXact, Settings } fails { pgood.Error } {
    loop {
        match w.wait(10000)? {
            .Stop => break ()
            .Reload | .Wake | .Timeout => {}
        }
        try { pgood.transaction() { cx => refresh(cx)? }? } catch { e => e.log() }
    }
}
```

*Illustrative. The loop, wait, transaction and recovery ran in API-P2.*

- The wrapper installs handlers, unblocks signals, connects if `database` is given, then enters Blood. `SIGHUP` uses `SignalHandlerForConfigReload`. `SIGTERM` uses `die` by default, so a long query cannot delay a shutdown and `wait` never returns `.Stop`. `stop: "graceful"` uses `SignalHandlerForShutdownRequest`, which lets the current round finish. That is what API-P2 ran.
- `wait` uses `WL_EXIT_ON_PM_DEATH`, reloads configuration on `SIGHUP` and checks interrupts.
- **`pgood.transaction`** takes a Blood closure (never passed to C). It starts a transaction, pushes a snapshot, lends the transaction's context, and commits. On failure it runs `AbortCurrentTransaction`, clears the aborted mark and returns the error. RAN: a worker alternated failing and succeeding rounds and kept going.
- An error that leaves the main function ends the worker with status 1, and Postgres restarts it after `restart_seconds`. A trap does the same. Neither restarts the server (RAN).
- Swallowed errors are invisible in a worker, so `e.log()` writes the original report to the server log. The lint for an empty catch is on.

Dynamic workers are an author service, so the function name is checked at build time:

```blood
@pg.workers
pub service Jobs {
    @pg.start(run: "refresh_one", wait: "startup")
    fn refresh_one(arg: Job) -> pgood.WorkerHandle fails { pgood.Error };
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
    fn totals() -> pgood.Locked<Stats>;
    @pg.slots(64) fn per_db() -> pgood.LockedArray<DbStats>;
    fn hits() -> pgood.AtomicU64;
    fn changed() -> pgood.Condition;
    @pg.entries(10000) fn seen() -> pgood.SharedMap<Key, Seen>;
}
```

| Major | Mechanism |
|---|---|
| 15, 16 | `shmem_request_hook`, `ShmemInitStruct`, a named LWLock tranche. Preload required. |
| 17, 18 | The same when preloaded; otherwise `GetNamedDSMSegment`, attached on first use. |
| 19 | `RegisterShmemCallbacks` when preloaded; otherwise `GetNamedDSMSegment`, `GetNamedDSA`, `GetNamedDSHash`. |

Glue picks one per major behind the same service. `preload: "auto"` uses DSM where possible; `"required"` always uses the main segment.

- Element types must be `@repr(C)`, `Copy`, pointer-free (the generator rejects `Ptr`, `MutPtr` and `CFn` fields) and valid when all bytes are zero. Memory starts zeroed, in C, with no Blood in the postmaster. `init: "name"` runs a Blood function under the init lock on first attach instead.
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
- `@pg.in_place pub fn bump(mut s: Big, by: u64)`. Glue exports it, and a C shim calls it with the real address while holding the lock. Blood allows `mut` `@repr(C)` structs and slices as export parameters (RAN). The function is reached through a generated service operation.

An upstream `MutPtr.view_mut(len)` would remove the need for the second (see section 16).

**Errors and traps under a lock** (RAN, 15,000 each way through PL/pgSQL handlers, holdoff count 0 afterwards): a failure runs `defer` and releases. A trap skips it, and `LWLockReleaseAll` during (sub)transaction abort releases. In a worker outside a transaction the process exits, and its exit callback releases. A trap can still leave a multi-step update half done. `update` stores only on success, so prefer it.

Rules, stated in the documentation and checked in assert builds: do not wait on a latch or condition while holding an LWLock; take locks in declaration order. An `@pg.shared` service has an order, so the shim can check it.

### 7.3 The rest

| Primitive | API | Notes |
|---|---|---|
| Spinlocks | **No guard.** `pgood.SpinCell<T>` with `get`, `set`, `add` and `swap`, each one C function, `T` at most 64 bytes | A trap or error while holding one hangs the server until `PANIC`. No Blood code runs under a spinlock. pgrx lets arbitrary Rust run there. |
| Atomics | `AtomicU32`, `AtomicU64`, `AtomicBool`: `load`, `store`, `fetch_add`, `fetch_or`, `compare_exchange` | Nothrow shims over `pg_atomic_*`. Blood's address-based atomics are closed to packages (RAN), so each is a C call. |
| Latches | `w.wait(ms)`, `pgood.wait_latch(ms, event)?`, `pgood.set_latch(pid)?` | Own wait-event name through `WaitEventExtensionNew` from 17, the generic one before. |
| Condition variables | `Condition.wait_until(ms) { ready() }?`, `signal`, `broadcast` | The predicate is a closure called from Blood; prepare, sleep and cancel are separate shims, with cancel in `defer`. |
| Advisory and heavyweight locks | `pgood.advisory_lock(key, .Transaction)?`, `rel.lock(mode)?` | |
| DSM | `DsmSegment` (linear), `pin`, `attach(handle)`, `ShmToc` | For custom parallel work. |
| DSA | `Dsa.alloc<T>()? -> DsaPtr<T>`; `area.get(p)?`, `area.set(p, v)?`, `area.free(p)?` | `DsaPtr` is a `Copy` offset that may live in shared memory. Lifetime across processes cannot be checked. |
| dshash | `SharedMap<K, V>`: `get`, `update`, `insert`, `remove`, `scan` | Each operation holds the partition lock inside one shim or a guard. pgrx has none. |
| `shm_mq` | `MqSender`, `MqReceiver`, linear | Receives lend bytes until the next receive. |

pgrx keeps `heapless` vectors, deques and maps under one lock. `LockedArray`, `pgood.Ring<T>` (a deque over an array) and `SharedMap` replace them.

## 8. Relations, tuples and storage

```blood
pub linear struct Rel { .. }
pub struct TupleDesc { .., priv rel: view Rel }
pub linear struct TableScan { .., priv rel: view Rel }
pub struct SlotRow { .., priv scan: view TableScan }

Storage.open(oid, .AccessShare)? -> Rel              Storage.try_open(oid, mode)? -> Option<Rel>
Storage.open_name("public.places", mode)? -> Rel     // RangeVarGetRelidExtended: safe against renames
Storage.close(move r)                                // keeps the lock until the transaction ends
Storage.close_unlock(move r, mode)
r.oid()  r.name()  r.namespace()  r.kind()  r.desc() -> TupleDesc from { r }  r.indexes()? -> Vec<Oid>
Storage.scan(r, snapshot, keys)? -> TableScan from { r }
Storage.index_scan(r, index, snapshot, keys)? -> TableScan from { r }
Storage.next(mut s)? -> Option<SlotRow> from { s }
```

The checker rejects reading a row after the next `next`, collecting rows in a `Vec`, closing a relation before its scan, and using a descriptor after close (API-P3). In C and in pgrx each of those is a silent use of freed or overwritten memory.

- **`close` keeps the lock**, as Postgres itself does for user tables. pgrx's `PgRelation::with_lock` releases it on drop. Both forms are named here so the choice is visible.
- **Rows** read columns through 03's cell reader. `slot.row(..)` deforms once for all requested columns. By-reference columns borrow from the slot: no copy while the row is alive.
- **`TupleDesc`** iterates `Attr { name, type, typmod, not_null, dropped, .. }`. The attribute array moved in 18; 01 supplies `tuple_desc_attr`.
- **Writing**: `Storage.insert(r, values)?`, `update(r, tid, values)?`, `delete(r, tid)?` go through the executor's `ExecSimpleRelation*` functions with an index-aware state, so indexes and constraints are maintained. `Storage.bulk_insert(r)?` is a linear handle over multi-insert. Raw `heap_insert` stays in `pgsys`. pgrx has none of these.
- **`Tid`** is a `Copy` struct with `block()`, `offset()`, `to_u64()`, `from_u64()`.
- Statistics counters: `r.count_scan()` and friends, as pgrx.

### Buffers and pages

```blood
Storage.read_buffer(r, fork, blockno, strategy)? -> Buffer from { r }     // linear pin
Storage.extend(r, fork)? -> Buffer from { r }
b.share()? -> SharedPage from { b }        b.exclusive()? -> LockedPage from { b }      // linear content locks
p.bytes() -> [u8] from { p }               p.item(offset)? -> [u8] from { p }           // zero copy
p.special() -> [u8] from { p }             p.free_space() -> u64
Storage.read_stream(r, fork, blocks)? -> ReadStream from { r }                          // 17 and later
```

- Page reads borrow shared buffers with no copy, and the borrow cannot outlive the content lock.
- **`LockedPage` has no write methods.** Changes go through WAL (section 9), so an unlogged change is not expressible without `pgsys.Raw`.
- Dropping a pin with a lock held does not compile, since the page borrows the buffer.
- `ReadStream` takes a **list** of blocks per batch, not a callback: the C callback pops from an array the Blood side refills. No Blood frame is entered from the I/O path. On 15 and 16 the same API uses `PrefetchBuffer` and `ReadBuffer`.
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

*Illustrative; the exact linear shape of `abandon` and `commit` is settled in API-8.* The page image is private memory, so a trap or error before `commit` changes nothing. The critical section is entirely inside `GenericXLogFinish`, in C. **No Blood runs in a critical section**, where any error is a `PANIC`. At most `MAX_GENERIC_XLOG_PAGES` pages; the next `page` call is an error.

**Custom resource managers** (15 and later, preload only):

```blood
@pg.rmgr(id: 128, name: "geo")
pub struct GeoRmgr {}
pub fn GeoRmgr.redo(r: pgood.WalRecord) needs { pgood.Redo } fails { pgood.Error } { .. }
pub fn GeoRmgr.describe(r: pgood.WalRecord, mut out: str) { .. }
pub fn GeoRmgr.identify(info: u8) -> Option<str> { .. }
```

- `redo` runs in the startup process and in every standby. Any error there stops recovery, and a trap is the same. The documentation says so in bold, and `Redo` provides only record access and buffer replay.
- Emitting: `pgood.WalRecord.build(info).data(bytes).buffer(b, .Standard, bytes).insert_with(changes)?`. `changes` is a list of page edits applied by the shim, so the critical section is again pure C.
- `decode` is available for logical decoding. IDs other than 128 must be reserved with the Postgres community; the generator reminds the author.
- pgrx has bindings only.

**Injected failure tests** for both: kill the server after each step, recover, and compare with a checksum of the expected state.

## 10. Transactions, triggers, snapshots and caches

- **`pgood.subxact`**, from 00. **`pgood.transaction`**, section 6.
- **Snapshots**: `Xact.active_snapshot()? -> Snapshot`, `Xact.push_latest()? -> SnapshotGuard` (linear). `Xact.register(s)?` returns a linear handle that may be held across `CommandCounterIncrement`.
- **XIDs**: `Xact.current_xid()?`, `current_xid_if_any()`, and `FullXid` as `u64`. pgrx's `xid_to_64bit` computes the epoch itself; use `FullTransactionId` functions.

**Transaction callbacks.** pgrx registers one-shot closures at run time. Blood cannot store a closure, so callbacks are declared, and the data they need lives in per-transaction state:

```blood
@pg.on_xact(pre_commit)
pub fn flush() needs { pgood.Backend, Dirty } fails { pgood.Error } { .. }

@pg.on_xact(abort)
pub fn forget() needs { Dirty } { .. }

@pg.session(lifetime: "transaction")
pub service Dirty { fn set() -> pgood.Session<DirtySet>; }
```

Events: `pre_commit`, `commit`, `abort`, `prepare`, `pre_prepare`, the parallel variants, and `@pg.on_subxact(start | commit | abort | pre_commit)`. Section 2.2 limits what each may use. Subtransaction rollback of transaction-lifetime state is the author's job, helped by `save_on_subxact: true`, which clones the value at each level.

**`Session<T>`** is 02's per-backend state. I add invalidation and shorter lifetimes:

```blood
Cache.regions().with(rebuild) { r => r.lookup(oid) }?
Cache.regions().update(rebuild) { mut r => .. }?
```

- `rebuild` is a named function run when the state is absent or invalid.
- `@pg.session(invalidate: "relcache", "syscache:PROCOID", "setting:max_rows")` marks it stale from the C fan-out. **The invalidation callback never touches the value.** It can fire inside any `table_open`, including one made while the value is borrowed; it only bumps a counter, checked at the next access.
- Lifetimes: `backend`, `transaction`, `portal`.
- Re-entry returns an error (section 2.4).

`@pg.on_relcache_inval` and `@pg.on_syscache_inval(cache)` exist for other needs. They are pure and may only call `pgood.atomic_note(..)` on declared counters.

**Triggers.** 04 generates the entry for `@pg.trigger`. The parameter type is supplied here:

```blood
@pg.trigger(name: "places_touch")
pub fn touch(cx: pgood.Context, t: pgood.Trigger) -> pgood.TriggerResult from { cx, t } needs { pgood.Backend } fails { pgood.Error } {
    let .Some(row) = t.new_row() else { return .Keep }
    .Replace(row.with(cx, "changed_at", pgood.now())?)
}
```

*Illustrative; `with` is 03's tuple builder.*

- `t.op()`, `t.when()`, `t.level()` are enums. `t.relation() -> view Rel`, `t.old_row()`, `t.new_row()`, `t.args()`, `t.name()`, and the transition table names. Everything is anchored to the call.
- `.Keep` returns the row Postgres would use, `.Skip` returns NULL, `.Replace(tuple)` returns a new one. The wrapper ignores the result where Postgres does: `AFTER` and statement triggers. pgrx authors must return the right tuple themselves.
- Called outside the trigger manager, the wrapper raises `39P01` before entering Blood.
- `pgood.EventTrigger` has `event()`, `tag()`, and `commands()?` and `dropped()?` over SPI.

**Types the server supplies**, for 04's list: `Context` (first), `Trigger`, `EventTrigger`, `Worker`, `ParallelWorker`, `SupportRequest`, every hook argument and `Prev` type, `ForeignScan`, `CustomScan`, `PlanRel`, `RelPaths`, `SlotWriter`, `PluginOptions`, `DecodedTx`, `Change`, `PluginOut` and `WalRecord`.

**Resource owners.** Blood-owned resources are covered by state boxes. For external resources, `pgood.on_release(cx, handle)` ties a state box to a context. `ResourceOwnerDesc` exists only from 17; `RegisterResourceReleaseCallback` serves 15 and 16. Both are raw, tier P2.

**Syscache.** `Catalog.proc(oid)? -> Option<ProcTuple>` returns a linear handle over the cached tuple, released with `ReleaseSysCache`. Fixed columns are typed getters generated from `catalog/pg_*.h`; nullable and variable ones go through `SysCacheGetAttr`. Every catalog with a syscache gets one. pgrx has `pg_proc` only. Plus `Catalog.type_oid("name")?`, `func_oid`, `relid`, `operator_oid`, `has_privilege(..)`, `search_path_namespace()`. Postgres 19 changed the cache identifier to an enum type, which 01 hides.

## 11. Scan providers and access methods

### 11.1 Common shape

State is the annotated struct (2.5). The scan argument (`pgood.ForeignScan`, `pgood.CustomScan`) lends what Postgres owns: `cx()` for the query context, `row_cx()` for the per-tuple context, `relation()`, `params()`, `private()`, `explain_only()`.

**Plan-time data** must survive `copyObject` and be serialized to workers. The author writes a `@derive(bind.Pack)` struct; glue packs it into one `bytea` constant in `fdw_private` or `custom_private` and unpacks it at begin. pgrx authors build node lists by hand.

**Rows** are written to a `SlotWriter`: `out.put(1, value)?`, `out.null(2)`, `out.done()`. The shim clears the slot first and stores a virtual tuple after. By-reference values are allocated in `row_cx`.

### 11.2 Foreign data wrappers

| Companion | Required | Postgres callback |
|---|---|---|
| `estimate` | yes | `GetForeignRelSize`, `GetForeignPaths`, `GetForeignPlan` |
| `begin`, `next` | yes | `BeginForeignScan`, `IterateForeignScan` |
| `rescan` | default: drop and begin again | `ReScanForeignScan` |
| `end` | no | `EndForeignScan`. Not called on error; for reporting, not cleanup. |
| `explain` | no | `ExplainForeignScan` |
| `columns`, `insert`, `update`, `delete`, `modify_begin`, `modify_end` | no | the modify family; the generator requires a consistent set |
| `analyze` | no | `AnalyzeForeignTable` |
| `import` | no | `ImportForeignSchema` |
| `parallel` group | no | section 12 |
| `validate_options` | no | the validator function |
| `batch_insert`, `truncate`, `async` group | no | tier P2 |
| join and upper pushdown, direct modify | raw | `GetForeignJoinPaths` and others, with `pgsys` arguments |

`estimate(rel: pgood.PlanRel) -> pgood.Estimate<P>` returns row count, width, costs, pushed-down conditions and the plan data. That covers most wrappers without touching a `Path`. 19 adds `ImportForeignStatistics`, exposed under `@pg.only(min: 19)`.

### 11.3 Custom scans

```blood
@pg.custom_scan(name: "geo_near")
pub struct Near { heap: Vec<Candidate>, at: u64 }
pub fn Near.paths(p: pgood.RelPaths) -> Option<pgood.CustomPath<NearPlan>> ..    // from set_rel_pathlist
pub fn Near.begin(cx: pgood.Context, scan: pgood.CustomScan, plan: NearPlan) -> Near ..
pub fn Near.next(mut s: Near, scan: pgood.CustomScan, mut out: pgood.SlotWriter) -> bool ..
```

Optional: `join_paths`, `upper_paths`, `rescan`, `end`, `explain`, `mark`, `restore`, `parallel`. Glue registers `CustomScanMethods`, installs the pathlist hook, builds the plan node and sets `custom_scan_tlist`. Child plans are available as `scan.child(i).next()? -> Option<SlotRow>`. `slotOps` (from 16) defaults to virtual.

### 11.4 Index access methods

`@pg.index_am(name: "geo_idx", can_order: false, ..)` with flag attributes for `IndexAmRoutine`. Three state structs, since build, scan and vacuum have different lifetimes:

| State | Companions |
|---|---|
| the AM | `insert`, `insert_cleanup` (17), `cost`, `options`, `validate`, `build_phase` |
| `build: "GeoBuild"` | `start(rel, heap)`, `row(mut b, tid, values)`, `finish(move b)` |
| `scan: "GeoScan"` | `begin`, `rescan(mut s, keys)`, `next(mut s) -> Option<Tid>`, `bitmap(mut s, mut out)`, `mark`, `restore` |
| `vacuum: "GeoVacuum"` | `start`, `delete(mut v, dead: DeadTids)`, `finish` |

- **C drives the build.** Glue's `ambuild` calls `start`, runs `table_index_build_scan` with a C callback that calls `row`, then `finish`. If Blood ran the heap scan while holding the state, `row` would find it busy.
- `row` is entered once per tuple without a guard of its own. If that is still too slow (API-P6), rows are batched in C and delivered as `[IndexRow]`.
- `DeadTids.filter(tids)` sends an array to C, which calls Postgres's callback for each.
- **Handler lifetime differs.** Before 19 Postgres `pfree`s the returned routine; in 19 it keeps the pointer (`InitIndexAmRoutine` in `relcache.c`). Glue returns a palloc'd copy on 15 to 18 and a static struct on 19.
- New in 18: `amcanhash`, `amconsistentequality`, `amconsistentordering`, `amgettreeheight`, strategy translation.
- Every page change goes through section 9.

### 11.5 Table access methods

`@pg.table_am(name: "..")` finds companions named after `TableAmRoutine` members, with **raw signatures from `pgsys`**, and generates guarded C wrappers and the handler. Authors get error safety, traps, state boxes and typed names, not lifetimes. Signatures changed in every major (17 of them in 19), so authors use `@pg.only`. A safe layer would need its own design after someone builds one of these.

## 12. Parallelism and logical decoding

### Parallel scans

A provider opts in with `shared: "GeoShared"`, a type under the same rules as 7.1:

| Companion | When |
|---|---|
| `shared_init(s) -> GeoShared` | leader, DSM created |
| `shared_reset(s, sh)` | rescan |
| `attach(s, sh)` | each worker |
| `shutdown(mut s, sh)` | before the DSM goes away |

`scan.shared() -> Option<Locked<GeoShared>>` is `None` when Postgres runs a parallel plan without workers, which it may always do. After `shutdown` it is `None` again, and glue clears it, so `explain` and `end` cannot touch freed DSM. pgrx documents that hazard; here it is an `Option`.

Custom parallel jobs use `@pg.parallel pub fn work(p: pgood.ParallelWorker, sh: ..)` and `pgood.run_parallel(..)`, over `ParallelContext`. Tier P2.

Parallel workers load the library again; box handles are per process and must never be put in shared memory. The generator rejects a `u64` named `*_handle` only by lint, so this is a documented rule.

### Logical decoding

```blood
@pg.output_plugin
pub struct JsonOut { with_xids: bool, buf: str }
pub fn JsonOut.startup(opts: pgood.PluginOptions) -> JsonOut fails { pgood.Error } { .. }
pub fn JsonOut.change(mut s: JsonOut, tx: pgood.DecodedTx, c: pgood.Change, mut out: pgood.PluginOut)
    needs { pgood.Mem, pgood.Catalog } fails { pgood.Error } { .. }
```

Companions: `startup`, `begin`, `change`, `commit` required; `truncate`, `message`, `filter_origin`, `shutdown`, the stream group and the two-phase group optional. `Change` lends `relation()`, `old()` and `new()` as rows. `out.text(..)` appends without an intermediate copy into the plugin's `StringInfo`; glue calls prepare and write once per callback.

Decoding uses a historic snapshot in which only catalogs can be read. The entry provides no `Spi` or `Storage`, so a query there does not compile. One plugin per library, because Postgres looks up `_PG_output_plugin_init` by name.

## 13. Logging, trees and raw callbacks

**Logging.** `Log.debug` to `Log.warning`, plus `Log.at(level, ..).detail(..).hint(..).emit()`. `ERROR` is a `fails` value. For `FATAL`, 02 offers only the raw call. I propose `Error.fatal()`, a level the wrapper raises after Blood returns, so defers run. A library log level below `log_min_messages` and `client_min_messages` is tested in a nothrow shim before the message is built: `Log.enabled(.Debug1)`.

**Interrupts and stack.** `pgood.check_interrupts()?`, `pgood.check_stack()?` (00).

**LISTEN and NOTIFY.** `pgood.notify(channel, payload)?`, `listen`, `unlisten`. The coalescing pattern from pgrx's `notify` example is `@pg.on_xact(pre_commit)` with transaction-local state.

**Trees.** `Tree` offers three things:

1. Views: `pgood.Query`, `PlannedStmt`, `RangeEntry`, `TargetEntry`, anchored to the hook argument that lent them.
2. A closed enum for expressions, with a catch-all, since node types vary by major:

   ```blood
   pub enum Expr { Var { .. }, Const { .. }, Param { .. }, OpExpr { .. }, FuncExpr { .. }, BoolExpr { .. }, .., Other { tag: u32 } }
   ```
3. Walking: `pgood.walk(node) { e => .. }?`. The closure stays in Blood. A shim, `pgood_children(node)`, runs Postgres's `expression_tree_walker` with a C callback that collects the immediate children into an array; Blood recurses and checks the stack at each level. One C function covers every node type on every major, with no generated walker to maintain. A recursive function that forwards such a closure compiles (RAN, checked).

Rewriting works the same way: collect children, transform in Blood, then run `expression_tree_mutator` with a C callback that substitutes the results in order (API-P9). Building nodes uses `Tree.make_var(..)`, `make_const(..)`, `make_op(..)`, `make_func(..)`; anything else is raw. `Tree.to_string(node)?` and `rewriteManip` helpers match pgrx.

Planner support functions are ordinary `@pg.fn` with `support: "name"` (04) and `@pg.support pub fn f(req: pgood.SupportRequest) -> Option<..>` here: `Simplify`, `Selectivity`, `Cost`, `Rows`, `IndexCondition`, `WFuncMonotonic`, `OptimizeWindowClause`, `ModifyInPlace` (each where the headers have it), and `InlineInFrom` from 19.

**Raw callbacks.** For any function pointer not covered above:

```blood
@pg.callback(type: "object_access_hook_type")
pub fn on_access(access: pgsys.ObjectAccessType, class: pgsys.Oid, obj: pgsys.Oid, sub: i32, arg: u64) needs { pgsys.Raw } fails { pgood.Error } { .. }

@pg.callbacks
pub service Cb { fn on_access() -> pgsys.object_access_hook_type; }
```

Glue takes the C signature from 01's typedef table, emits the wrapper, and returns its address through the service. This is how an author passes a callback to a raw Postgres function without a closure (D7) or hand-written C. `nothrow: true` selects the other wrapper.

**Raw equivalents.** Every handle here converts: `rel.raw()`, `conn.raw()`, `scan.raw()`, and `pgood.Rel.from_raw(..)` under `std.Unsafe`. Nothing in this document hides a `pgsys` function (R4).

## 14. Parity with pgrx

Priority: **P0** needed for a credible first release, **P1** for parity, **P2** after parity, **P3** on demand. "Owner" is the spec that designs it.

### Modules

| pgrx module | PGOOD | Owner | Pri |
|---|---|---|---|
| `spi`, `client`, `cursor`, `query`, `tuple` | Section 3; stale results rejected at compile time; explicit read-only | 05 | P0 |
| `guc` | Section 4; enum, check functions; assign hooks replaced; scoped settings added | 05 | P0 |
| `bgworkers` | Section 6; checked names, typed payload | 05 | P0 |
| `callbacks` | Section 10; declared, not run-time closures | 05 | P0 |
| `lwlock` | Section 7.2; `dsm` and `scan` submodules become 7.1 and 12 | 05 | P0 |
| `shmem` | Section 7.1; DSM without preload from 17 | 05 | P0 |
| `atomics` | Section 7.3 | 05 | P0 |
| `spinlock` | `SpinCell` only; no guard, by design | 05 | P1 |
| `rel` | Section 8; lock retained by default | 05 | P0 |
| `tupdesc`, `heap_tuple`, `htup` | Descriptor and slots here; tuple building and `HeapTuple` types | 05, 03 | P0 |
| `itemptr`, `xid` | `Tid`, `FullXid` | 05 | P1 |
| `namespace`, `wrappers` (`regtypein`) | `Catalog` lookups | 05 | P1 |
| `nodes` | Section 13 | 05 | P1 |
| `pg_catalog` (`pg_proc` only) | All syscache-backed catalogs, generated | 05, 01 | P1 |
| `interrupts`, `misc` | `check_interrupts`; hashing through `std.hash` | 05 | P0 |
| `trigger_support` | `pgood.Trigger`, section 10; event triggers added | 05 | P0 |
| `aggregate` | | 03, 04 | P0 |
| `iter` (SRFs) | `Rows<T>` sink | 03 | P0 |
| `datum`, `array`, `datetime`, `nullable`, `varlena`, `toast`, `stringinfo`, `enum_helper`, `inoutfuncs`, `list`, `layout`, `slice`, `ptr` | | 03 | P0 |
| `callconv`, `fcinfo`, `fn_call` | Glue; `pgood.call(..)` for dynamic calls | 03, 04 | P0 |
| `memcxt`, `memcx`, `palloc`, `pgbox` | `Context`; no `PgBox`, since raw pointers and anchors cover it | 02 | P0 |
| `pg_sys`, `ffi` | `pgsys` | 01 | P0 |

### Examples

Each becomes a PGOOD example in CI unless noted.

| pgrx example | How | Pri |
|---|---|---|
| `aggregate`, `generic_agg` | 03 and 04; generics need one declaration per SQL type | P0 |
| `arrays`, `bytea`, `composite_type`, `datetime`, `json`, `numeric`, `range`, `strings` | 03 | P0 |
| `custom_types`, `postgres_type_variants`, `operators`, `custom_sql`, `schemas` | 03 and 04 | P0 |
| `bad_ideas` | Kept: panics, `FATAL`, endless loop with cancel, file writes. HTTP needs `caps: [.Net]`. | P1 |
| `benching` | 06 | P1 |
| `bgworker` | Section 6 | P0 |
| `custom_libname`, `versioned_so`, `versioned_custom_libname_so`, `packaging`, `migration_fragments` | 06 and 04 | P1 |
| `errors`, `pgtrybuilder` | 02; recovery only inside `subxact` | P0 |
| `hooks` | Section 5; no per-major copies of the hook | P0 |
| `memory_contexts` | 02; worker part uses `transaction`'s `cx` | P0 |
| `nostd` | Not applicable. | |
| `notify` | Section 13 and transaction-local state | P1 |
| `parallel_scan_lwlock` | Section 12 | P1 |
| `pglz_inspect` | Raw calls to `pglz_compress` through `pgsys`; SPI sampling | P1 |
| `pgthread` | Not supported: no Blood threads in a backend (00). The example's point, refusing Postgres calls from a thread, is met by `caps: []`. | |
| `rewrite_manip` | `Tree` | P1 |
| `shmem` | Section 7; `Ring` and `SharedMap` replace `heapless` | P0 |
| `spi`, `spi_srf` | Section 3 with 03's sink | P0 |
| `srf` | 03 | P0 |
| `subtrans_infos` | Raw calls plus a held LWLock around `SubTransGetParent`; tests the holdoff rule | P1 |
| `triggers` | Section 10 | P0 |
| `wal_decoder` | Section 12 | P1 |

### Beyond pgrx

pgrx reaches these only through raw bindings. A search of `pgrx/src` and the examples finds no use of `IndexAmRoutine`, custom scans, generic WAL, DSA or dshash. The syscache is used internally, for `pg_proc`, enums and composite types. FDWs appear only as a hand-written example.

| Feature | Section | Pri |
|---|---|---|
| Hooks as declarations, with version differences absorbed | 5 | P0 |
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
| Table access methods | 11.5 | P3 |

## 15. Interfaces needed from other specs

| ID | From | Need |
|---|---|---|
| N1 | 02 | Restored holdoff counts in the catch path. **Already there** (`pgood_catch`). |
| N2 | 02 | A top-level counterpart of `pgood_sub_rollback`: `AbortCurrentTransaction`, restore context, clear the aborted mark. A held-lock check in `pgood_sub_begin`. |
| N3 | 02 | `Kept<T>`; `Error.log()`; an error level for `FATAL`; the put-then-drop order in `pgood_bound_drop`; `CallbackSafe` extended with atomics and `set_latch`. |
| N4 | 03 | A cell reader that detoasts in a service operation and hands a **pure** conversion trait the borrowed bytes. A trait method cannot detoast. `SlotWriter`, `Rows` and row deforming use the same trait. |
| N5 | 04 | Companion lookup, author services backed by C statics, hook wrappers, `_PG_init` ordering, vtable emission from 01's struct table, and error mapping for `service_wiring` in glue. |
| N6 | 01 | Per major: hook and callback typedefs, vtable structs with member order, syscache identifiers and catalog columns, node tags, nothrow classification of `SetLatch` and `pg_atomic_*`. |
| N7 | 06 | A test cluster option for preload, a two-server mode for decoding and recovery, crash-and-recover support, and the installed library name. |

## 16. Conflicts with the architecture

Items 1 to 3 were found independently by 02, whose `frame.c` already fixes them; 00 should be updated to match. Item 4 is also 04's X1.

1. **Section 3.5, step 3.** "While the nest level is above `nest_level`, call `RollbackAndReleaseCurrentSubTransaction`" is wrong when the frame was entered outside a transaction. A worker that traps inside its own transaction dies with `FATAL: ... unexpected state STARTED` (RAN, all majors). 02 stops at level 1 and lets process exit abort. Calling `AbortCurrentTransaction` when `nest_level` is 0 also works (RAN).
2. **Section 3.4.** `aborted` holds "the current transaction nest level", with 0 meaning not aborted. Outside a transaction the level is 0, so an error in a worker loop, `ClientAuthentication` or `_PG_init` would not mark the frame. Required: a separate flag.
3. **Section 3.3, step 2.** The catch path must also restore the interrupt holdoff counts. Without it, releasing an LWLock in `defer` aborts an assert-enabled server (RAN).
4. **Section 6.4, step 4.** `pgood.FromDatum` as a trait cannot detoast or allocate, because trait methods cannot declare `needs` (RAN). See N4.
5. **Section 4.3.** Anchored values cannot be stored in callback state: `std.hot` refuses views (RAN, checked). `Kept<T>` fills the gap.
6. **Section 9** assigns SRFs to 05. This document leaves them to 03, following its own brief. Triggers are in section 10.

With 02: its hook example passes `pgood.Prev<ExecutorStart>` and always wraps the chain. Section 5 keeps the name but uses one type per hook and prefers `before` and `after`.

For 00's upstream list: **U6**, a public `MutPtr.view_mut(len)`; **U7**, address-based atomics under `std.Unsafe`; **U8**, a `std.hot` operation that frees a taken box.

A15 has partial results: anchors were enforced through `let .Some(x) = .. else`, through `Vec`, and through a closure that tried to stash its argument. `Map` and enum payloads are untested.

## 17. Probes

Programs are in local scratch space and move to `probes/` in API-1.

Done, Blood 0.0.19, macOS arm64:

| ID | Question | Result |
|---|---|---|
| API-P1 | Can a Blood value with owned fields live behind a C handle, survive failures and traps, and be freed? | RAN, dev and release: yes, with the put-then-drop step. 300,000 clean and 200,000 trapping cycles. 65,534 slots. |
| API-P2 | Do a chained hook, an FDW with boxed state, an LWLock guard and a worker behave under error, author failure and trap? | RAN on 15.19 to 19rc1, dev and release: yes, identical output. Negative controls: no holdoff restore, backend aborts (18.6); no top-level abort, worker `FATAL` (all majors). |
| API-P3 | Does the checker enforce the lifetimes in sections 3, 5, 7 and 8? | RAN (checked): 12 of 12 wrong programs rejected, 7 correct ones accepted. |
| API-P4 | Can a trait method use services? | RAN: no, `old_syntax`, "traits are strictly pure". |
| API-P5 | Can a mutable slice be minted from an address? | RAN: no, `cannot_mutate_immutable_borrow`. `MutPtr` read and write work, and `mut` export parameters work. |

Open:

| ID | Question | Smallest program | Expected | Fallback |
|---|---|---|---|---|
| API-P6 | What does a boxed callback cost per row? | API-P2's FDW over 10 million rows against a C one | under 100 ns extra | batch rows across the boundary |
| API-P7 | Does the state box work in parallel workers and with DSM shutdown? | The FDW with `shared`, four workers, `LIMIT` | correct counts, no access after shutdown | parallel support raw only |
| API-P8 | Can Blood run in the startup process and in every standby? | A resource manager whose `redo` counts; crash and recover | same count | redo in C only |
| API-P9 | Do walker and mutator visit children in the same order for all node types? | Collect, replace with copies, compare with `equal()` over the regression suite's queries | always equal | generate a mutator per node type |
| API-P10 | Do all P2 results hold on Linux x86-64 and arm64? | API-P1 to P3 there | same | as 00's A11 |
| API-P11 | Does an `around` hook on `ExecutorRun` survive deep nesting and cancel? | Recursive PL/pgSQL with `statement_timeout` | clean cancel, no crash | remove `around` for `ExecutorRun` |
| API-P12 | Does a struct passed `mut` from C to an export see concurrent changes correctly under a lock? | Two backends, 10 million increments each | exact total | value copies only |
| API-P13 | Does boxed state behave when a library is loaded by two extensions' backends with nested scans? | Two libraries, one scan inside the other | independent | document one library |

## 18. Test strategy

- **Failure matrix.** Every entry kind is run with success, author failure, Postgres error, trap, cancel and `LIMIT`, directly and inside a PL/pgSQL handler, on assert builds. After each: no live states, no held locks or pins, holdoff count 0, same backend answers. Generated from the entry table, so a new kind cannot skip it.
- **Rejection suite.** API-P3's programs, with expected codes (00, AR-9).
- **Capability suite.** For each row of 2.2, a function needing a forbidden service must fail to build.
- **Chaining.** Loaded before and after `pg_stat_statements` and `auto_explain`, with their results unchanged.
- **Concurrency.** `pgbench` on shared counters, maps and rings, with exact totals; TAP-style tests for latches and conditions.
- **Recovery.** `wal_consistency_checking`, crash after each WAL step, standby comparison.
- **Access methods.** An index AM answers the same queries as a sequential scan on random data, plus `amvalidate` and vacuum.
- **Without a server.** Author services replaced by test layers.

## 19. Work items

| ID | Work | Depends on | Accepted when |
|---|---|---|---|
| API-1 | Move API-P1 to P5 into `probes/` | 00 AR-1 | one command reproduces them, with negative controls |
| API-2 | Extend 02's `Bound` with `Slot` and the drop protocol; slot accounting | AR-6, 02 | failure matrix passes for a synthetic entry; 200,000 traps leave no slot in use |
| API-3 | Companion lookup and vtable emission | 04, 01 (N5, N6) | wrong name, missing required and wrong type each report at the author's line |
| API-4 | SPI, cursors, static plans | AR-6, 03 (N4) | section 3 table is in the rejection suite; `spi` and `spi_srf` examples pass |
| API-5 | Settings | 04 | all types, contexts, check functions and `with_settings`; survives parallel worker startup |
| API-6 | Hooks: four modes, argument structs, chain wrappers | API-3 | `hooks` example builds from one source for five majors; chaining suite passes |
| API-7 | Workers, `transaction`, latches, triggers | 02 (N2) | a worker recovers from 10,000 failed transactions without growth; restart after a trap; `triggers` example passes |
| API-8 | Relations, scans, slots, buffers, pages, generic WAL | API-2, 01 | a page-writing example passes the recovery suite |
| API-9 | Shared memory, LWLocks, atomics, `SpinCell`, `Ring` | 02 (N1), 04 | exact totals under `pgbench`; works without preload on 17 and later |
| API-10 | Transaction callbacks, `Session` lifetimes, invalidation fan-out | API-2 | a cache is rebuilt after `ALTER TABLE` in another session; invalidation during a borrow is safe |
| API-11 | Catalog and syscache | 01 | every syscache-backed catalog readable on every major |
| API-12 | Trees: views, `Expr`, `walk`, `rewrite`, support functions | 01, API-P9 | walk visits what the C walker visits over the regression queries |
| API-13 | Foreign data wrappers | API-3, API-2 | scan, modify, analyze and import example; failure matrix |
| API-14 | Custom scans | API-13, API-12 | example node with EXPLAIN, rescan and a child plan |
| API-15 | Index access method | API-8, API-3 | example index passes the access method suite on every major |
| API-16 | Logical decoding | API-3 | `wal_decoder` parity; an SPI call in a decoder fails to build |
| API-17 | Parallel scans | API-9, API-13, API-P7 | `parallel_scan_lwlock` parity |
| API-18 | `dshash`, DSA, conditions, `shm_mq`, `ParallelContext` | API-9 | stress tests |
| API-19 | Custom resource managers | API-8, API-P8 | recovery and standby suites |
| API-20 | Table AM wrappers | API-3 | a trivial in-memory table AM runs on every major |
| API-21 | `@pg.callback` and `Cb` services | API-3 | any typedef in 01's table can be implemented and passed to a raw call |
| API-22 | Port the pgrx examples in section 14 | all P0 and P1 items | each passes on every major |

## 20. Risks

| Risk | Response |
|---|---|
| `std.hot` was built for hot reload and may change | Used in one file; covered by the conformance suite. Fallback: `Copy` state in palloc memory with no owned fields. |
| A trap in state leaks the state's memory | Counted per backend (00); a scan is poisoned, not reused |
| Companion names feel magic | Fixed lists, near-miss warnings, `pgood expand` shows the glue |
| Deep safe APIs lag new majors | Raw access and `@pg.callback` always work first |
| Locks held through a trap leave half-updated data | `update` stores once; document multi-step updates |
| The scope is large | Tiers in section 14; P2 and P3 do not block a release |
