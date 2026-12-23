# 02. Runtime and safety

This document specifies what stands between Postgres and Blood: how errors cross in each direction, what a trap does, how subtransactions and memory contexts work, how Blood state outlives a call, and what the Blood runtime does inside a backend. It serves R3 and R5, and supplies the lifetime machinery R6 builds on. It follows [00-architecture.md](00-architecture.md).

**Evidence.** Blood 0.0.19, source cited at commit `ffbc467`. Postgres source cited from 18.6 unless a version is given.

- **RAN**: compiled and executed inside Postgres on five majors: 15, 16, 17, 18 and 19. On macOS arm64 the servers have assertions; on Linux x86-64 they do not. Section 13 names the programs.
- **VERIFIED**: read in source at the symbol cited.
- **ASSUMED**: neither. Each has a probe in [section 13](#13-probes).

`F1` to `F10` are probes made after the [review](90-review.md); results are in [PROBES.md](PROBES.md).

## 1. Decisions

| # | Decision |
|---|---|
| RT1 | C holds no logic, and generators write all of it: wrappers, entry points, and one fixed helper of about 40 statements. |
| RT2 | Saving a caught error is itself guarded. Without that, running out of memory while copying an error jumps over Blood. |
| RT3 | A caught error waits, and is raised when Blood returns. Only `subxact` removes it. This is one pointer per call, because Blood's types cannot express it (3.4). |
| RT4 | Nothing is refused after an error, and nothing is repaired. Releases that an abort does anyway are skipped. Postgres's abort cleans up. |
| RT5 | A subtransaction is rolled back to its nest level, not by one step. |
| RT6 | Blood never raises. It leaves an error for the entry point, which raises it when no Blood frame is left. |
| RT7 | A trap is an `ERROR` with SQLSTATE `XX000`, or `53200` when Blood ran out of memory. |
| RT8 | Blood state that outlives a call is parked in palloc memory as `Held<T>` and dropped by a memory context callback. There is one mechanism for scans, caches, sessions and aggregates. |
| RT9 | Callbacks that must not throw get a separate entry point and a smaller set of services. |
| RT10 | No Blood threads and no Blood signal handlers in a backend. |
| RT11 | Blood's allocator is never redirected into `palloc`. Interposing it to count bytes works and is deferred (6.6). |
| RT12 | A query cancel is not recoverable by `subxact` unless the author asks for it by name. |
| RT13 | Misuse that types cannot catch is documented in one sentence. There is no run-time check for it. |

## 2. The C core

**The generators write the C.** Nobody writes any by hand, for PGOOD or for an extension. There are three kinds:

| C | Written by | Decides anything? |
|---|---|---|
| Wrappers of functions, macros and globals | bindgen, from the headers ([01](01-bindings.md)) | no |
| Entry points | the glue generator, from annotations ([04](04-codegen-and-schema.md)) | no |
| `pgood.h` and `pgood.c` | emitted unchanged with every extension | only how to catch and raise |

[`pgood.h` and `pgood.c`](../../probes/bindings/common/gen/base/) are 113 lines with comments. They replaced 550 lines that held frames, saved errors, an abort mark and repairs. All of it RAN, over bindings made by the prototype generator.

### 2.1 Wrappers and entry points

**A wrapper** is this, for each Postgres function, macro or global that can raise:

```c
ErrorData *pgsys_table_open(uint32 a0, int32 a1, uint64 *ret) { PGOOD_WRAP(*ret = (uint64) table_open(a0, a1)); }

#define PGOOD_WRAP(...) \
    MemoryContext const cxt_ = CurrentMemoryContext; \
    PG_TRY(); { __VA_ARGS__; } PG_CATCH(); { return pgood_catch(cxt_); } PG_END_TRY(); \
    return NULL
```

- The result is NULL, or the caught error. `ret` is not written on failure; Blood initializes it.
- **Nothrow**: what is proved unable to raise (01 section 7.2) gets a plain call that returns its value. So does a macro or a `volatile` global that only reads.
- **Batched**: a wrapper may loop over many items under one guard, where a guard per item costs too much. It decides nothing. None is written yet.
- `MemoryContextDelete` is guarded. It runs reset callbacks, and those are arbitrary code (VERIFIED, `MemoryContextCallResetCallbacks`).

**An entry point** is this, for each function or callback that Postgres calls. It is the template for CODEGEN-W4 and W5. The probes generate theirs from `@export` declarations with [`entries.awk`](../../probes/bindings/common/entries.awk), which stands in for the glue generator.

```c
extern int32 sql_add(int32, int64);                 /* the Blood export */
PG_FUNCTION_INFO_V1(add);
Datum
add(PG_FUNCTION_ARGS)
{
    Datum ret = 0;

    PGOOD_ENTER(ret = Int32GetDatum(sql_add(DatumGetInt32(fcinfo->args[0].value), DatumGetInt64(fcinfo->args[1].value))), pgood_raise);
    return ret;
}

void entry_dropped(void *arg) { PGOOD_CALLBACK(callback_dropped((uint64) arg)); }   /* must not raise */
void _PG_init(void)           { PGOOD_ENTER(pg_init(), pgood_raise); }
PGDLLEXPORT void worker_main(Datum arg) { PGOOD_ENTER(main_worker_main(arg), pgood_raise); }
```

- **Arguments and results go by value.** Each SQL type has one C conversion. A type held by reference goes as its `Datum`, and Blood detoasts it, because `CALL` must not raise.
- A nullable argument adds its flag, `fcinfo->args[i].isnull`. A nullable result adds an `int32 *` that is copied to `fcinfo->isnull`. The probes needed neither.
- A Blood body that reads `fcinfo` itself, or calls Postgres, pays for Blood's whole export boundary (section 11).
- **Every Blood export is in the glue package.** Blood emits the exports of the package it builds and not those of its dependencies, and Blood code may not call an export (`service_wiring`; RAN). So `pgood` supplies plain functions, and glue holds the exports, `pgood_trapped` and `pgood_report` included.

```c
typedef struct PgoodCall {      /* one call from Postgres into Blood */
    struct PgoodCall *outer;
    ErrorData *error;           /* raised when Blood returns */
    int32      level;           /* the outermost open subxact, or 0 */
} PgoodCall;

#define PGOOD_ENTER(CALL, FAILED) \
    PgoodCall c_ = {pgood_call}; \
    pgood_call = &c_; \
    CALL; \
    if (unlikely(c_.error || blood_last_trap_code())) { pgood_trap(); FAILED(); } \
    pgood_call = c_.outer
```

Blood owns the two fields, and C only raises `error`. `PGOOD_CALLBACK` is the same with `pgood_report`, a Blood export, in place of `pgood_raise`. It also puts back the two interrupt counts (8). `PGOOD_LOG` is for `emit_log_hook` alone (8.1).

`pgood.c` also holds `uint64 pgood_slot[2]`, through which Blood borrows bytes at an address (00 section 4.4).

### 2.2 Catching

```c
ErrorData *
pgood_catch(MemoryContext cxt)
{
    static ErrorData lost = { .elevel = ERROR, .message = "error detail was lost ...", ... };
    ErrorData *volatile e = &lost;

    lost.sqlerrcode = geterrcode();
    PG_TRY();
    {
        MemoryContextSwitchTo(AllocSetContextCreate(ErrorContext, "pgood error", ...));
        e = CopyErrorData();
        MemoryContextSetParent(e->assoc_context, TopMemoryContext);
    }
    PG_CATCH(); {} PG_END_TRY();
    FlushErrorState();
    MemoryContextSwitchTo(cxt);
    return e;
}
```

| Line | Why it cannot go |
|---|---|
| `geterrcode`, `CopyErrorData`, `FlushErrorState` | They must run inside `PG_CATCH`, before anything else can raise. |
| The nested guard | `CopyErrorData` allocates up to 20 times (VERIFIED, `elog.c`), and our own handler is already gone. Without the guard, a failure there skips `defer` and loses the SQLSTATE (RAN, as a control). |
| `lost` | What is returned when the copy fails. It keeps the SQLSTATE. |
| A context per error | `FreeErrorData` never frees four of the strings that `CopyErrorData` makes (VERIFIED, all five majors). |
| Under `ErrorContext`, then under `TopMemoryContext` | A failed copy is freed by `FlushErrorState`. A good one survives a rollback. |
| Restore the memory context | Otherwise Blood would run in `ErrorContext`, which the next flush empties. |

**The resource owner and the interrupt holdoff counts are not restored.** An earlier version did. Only releases needed it, and they no longer run after an error (2.5).

### 2.3 Raising

```c
void
pgood_trap(void)
{
    int32 code = blood_last_trap_code();
    char  msg[1024];                    /* entering Blood clears its own copy */

    if (!code) return;
    strlcpy(msg, blood_last_trap_msg(), sizeof msg);
    pgood_trapped(code, msg, strlen(msg));          /* Blood */
    if (!pgood_call->error)             /* it trapped as well */
        pgood_call->error = &twice;     /* a static ErrorData */
}

void
pgood_raise(void)
{
    ErrorData *e = pgood_call->error;

    pgood_call = pgood_call->outer;
    if (e->assoc_context)               /* freed with the copy that ReThrowError makes */
        MemoryContextSetParent(e->assoc_context, ErrorContext);
    ReThrowError(e);
}
```

The questions that could have forced more C, each answered by a probe (`errors`, `traps`):

- **After a trap, can C call Blood again?** Yes. Blood has unwound to its export, and the next export starts clean. `pgood_trapped` is ordinary Blood: it rolls back open subtransactions, chooses the SQLSTATE, builds the text and leaves an error.
- **What if that traps too?** A fixed error is raised (RAN, forced).
- **Can Blood copy the trap message itself?** No. Entering an export resets the message before the body runs (VERIFIED, `__blood_trap_guard_reset`).
- **Can Blood do the work of `pgood_raise` before it returns?** No. The context must move under `ErrorContext` last, because any flush in between would free it. An error that the body swallowed reaches no Blood code at the end.
- **Is a Blood frame ever below a jump?** No. Wrappers jump only to themselves, and `pgood_raise` runs after Blood has returned.
- **What if `ReThrowError` runs out of memory?** Postgres keeps a reserve in `ErrorContext` for that, and no Blood frame is there to be harmed.

**`pgood_trap` is all that C does about a trap.** If Blood gains a hook that calls C at the moment of a trap, this function becomes that hook, and `PGOOD_ENTER` tests only `c_.error`. The hook must then know whether the entry may raise, because a callback may not.

### 2.4 What Blood does

Everything else is about 200 lines of Blood, [`error.blood`](../../probes/bindings/common/gen/base/error.blood), which generated wrappers use, and [`rt.blood`](../../probes/runtime/common/src/rt.blood), over the same generated bindings that anyone can call.

- `ok(e)` turns a wrapper's result into `fail Error`, and leaves the `ErrorData` waiting.
- **The first error waits, and only a cancel replaces it.** A `defer` can fail while an error is on its way out. If the newer error took over, the reason for the cleanup would be lost. A cancel must win, or a translated cancel would be swallowed by a caller's `WHEN OTHERS` (RAN, both, as controls).
- `hand_over(e)` runs at the end of a body that fails. An error that Blood made or translated replaces the waiting one, except a cancel.
- If Blood returns normally while an error waits, the entry point raises it. So `catch { _ => 0 }` around a failed query does not hide the failure (RAN).

**Later calls are not refused.** Code that catches an error and goes on calling Postgres without `subxact` does what C code after a bare `PG_CATCH` does. The error is raised when it returns.

### 2.5 Cleanup belongs to the abort

Between a caught error and the abort, Postgres's state is what the failed code left. Page locks may be held, the resource owner may be another one, and the interrupt count is 0. **So a release that the abort would do anyway does nothing while an error waits:**

```blood
fn unpin(b: Buffer) needs { std.Unsafe, pgsys.Headers, pgood.Core } { if !failed() { try { pgsys.ReleaseBuffer(b.id)? } catch { _ => {} } } }   // a failure here waits, like any other
```

`failed` is one load behind a call. The alternative was to call through, as C and pgrx do. It is wrong for ordinary code with one pin and one lock (RAN, each as a control):

- Unpinning a page that failed code left locked fails an assertion. On 19 without assertions, **no session can lock that page again**.
- Resuming interrupts, or unlocking a page, takes the count below zero after `errfinish` has zeroed it. That is an assertion failure, or a session that never sees a cancel.

An earlier version called through and repaired the state first. It needed 200 lines of C, and three rounds of fixes.

[`leftovers`](../../probes/runtime/leftovers/) checks that nothing leaks. For each kind of handle it ran a failing statement, a failing `subxact`, and a handle taken outside a `subxact` that fails: buffer pin, page lock, relation, syscache tuple, table scan, active and registered snapshot, row type, file, SPI connection and LWLock. The failing code also changed the user ID. It did the same in a background worker with no transaction, where the exit releases. There were no leak warnings. It also ran the cases that used to be special: an error that leaves another owner current, and one that leaves a page locked.

**What still runs after an error:** all Blood code, `MemoryContextDelete` and `pfree`, and any release that no abort does. The last kind is few: kept SPI plans, session-level advisory locks, and wait event sets on 15 and 16.

**Hazards that C has too, and we leave alone:**

- A failed `subxact` releases LWLocks taken outside it, and before 19 page locks as well. It also zeroes the interrupt count. Do not hold a lock or interrupts across one.
- On 19, code that fails inside a `subxact` can leave a page locked that was pinned outside it. The subtransaction does not unlock it.
- A replication slot that failed code acquired stays acquired after a `subxact`, as after a PL/pgSQL exception block (RAN, both).
- Locking a page twice waits forever.

### 2.6 Why nothing needs repair

This compares every step of `AbortTransaction`, `AbortSubTransaction` and the error path of `PostgresMain` across the five majors (VERIFIED). Between the error and the abort only Blood, memory release and nothrow calls normally run.

| State | Why it can wait |
|---|---|
| `PG_exception_stack`, `error_context_stack` | `PG_CATCH` restores them. |
| Resource owner, LWLocks, pins, page locks, I/O in progress, snapshots, SPI stack, scans, portals, files, caches | Only releases read them, and those are skipped. |
| Interrupt counts | 0, so a cancel is still seen. |
| Critical section | An error there is a `PANIC`. |
| User ID, GUC values, reindex and parallel mode | A getter reports the failed code's value until the abort (RAN for the user ID). C has the same. |
| Wait for a heavyweight lock | Cancel, timeout and deadlock clear it before they raise. |
| `XLogBeginInsert` state, triggers, `NOTIFY`, large objects, combo CIDs, logical decoding | Used only through calls that belong before the error. |
| Timeouts, wait event, progress, process title | Cosmetic. |

## 3. Errors in Blood

### 3.1 Types

```blood
@derive(Copy, Eq) pub struct SqlState { pub packed: i32 }
pub const INVALID_TEXT: SqlState = SqlState { packed: 33685634 }   // generated from errcodes.txt

pub struct Report {
    pub message: str,
    pub detail: str = "",
    pub hint: str = "",
    pub context: str = "",
    pub schema: str = "", pub table: str = "", pub column: str = "",
    pub datatype: str = "", pub constraint: str = "",
}
pub struct Error { priv state: SqlState, priv raised: bool, priv report: Box<Report>, .. }
pub struct Aborted { pub error: Error }     // from subxact only, see 5.2
```

| Operation | Needs | Meaning |
|---|---|---|
| `Error.new(state, message)` | nothing | The common case. |
| `Error.of(state, Report { .. })` | nothing | Every field. |
| `e.state()`, `e.report()` | nothing | Work for both kinds. |
| `Error.context(move e, line)` | nothing | Adds a `CONTEXT` line. |
| `pgood.Log.emit(level, report)` | `Log`, `fails { Error }` | `DEBUG` to `WARNING`, and `LOG`. |

A caught error is copied into Blood in full, table and constraint names included (RAN). So an `Error` stays valid after its `ErrorData` is gone, and no id or slot is needed. The probe's `Error` has the same fields in plain vectors.

`Error.new` needs no service, so a pure function can fail without gaining a `needs` row. Adding context reads like this:

```blood
let n = try { parse(row)? } catch { e => fail Error.context(move e, "while reading row $i") }
```

A closure form, `context(|| "...") { ... }`, is not available. Blood closures forward a generic `fails E` and cannot name a concrete failure type (RAN, `syntax_error`), so the helper could not touch the error.

### 3.2 From Blood to Postgres

Glue ends every fallible body the same way:

```blood
        try { geo.places(a0)? } catch { e => { pgood.hand_over(e); 0 } }
```

The body needs no status to return: the waiting error is the status.

`hand_over` builds an `ErrorData` for an error that Blood made, and passes it to the ordinary wrapper of `ThrowErrorData`, which catches it at once. That detour adds the server's `CONTEXT` lines. Text from Blood is never a format string: a message, detail and hint containing `%s`, `%%`, `%m` and `%n` printed literally (RAN). An error from Postgres goes back unchanged: SQLSTATE, detail, hint, context and source location survive (RAN).

If there is no memory to build the error, that failure waits in its place.

**Soft errors.** When an input function was called with an `ErrorSaveContext` in `fcinfo->context` (16 and later) and no Postgres error waits, glue passes the error to `errsave_start` and `errsave_finish` through a wrapper instead. An author's `parse` that fails then works with `pg_input_is_valid` and `COPY ... ON_ERROR ignore`. ASSUMED (P14).

### 3.3 Text encoding

Blood strings are UTF-8. Server messages are in the database encoding.

| Direction | Rule |
|---|---|
| Blood to server | `pg_any_to_server` from UTF-8. If it fails, non-ASCII bytes become `?`. An error about an error is worse than a lossy message. |
| Server to Blood | `pg_server_to_any` to UTF-8. In a `SQL_ASCII` database, invalid sequences become U+FFFD. |
| NUL inside a Blood string | Replaced with `\0` as two characters. C would truncate the message. |

### 3.4 Why the waiting error is state and not a type

The wish was that only `subxact` can turn a Postgres error into a value, so that other code can add to an error but not drop it. Blood's types do not give that today (RAN, `api`):

| Attempt | Result |
|---|---|
| A linear error in a `fails` row | Refused, `invalid_error_type`. |
| An ordinary error in a `fails` row | `catch { _ => {} }` drops it. Nothing marks that. |
| A linear error in `Result<T, PgError>` | Works with `?`, and dropping it is refused. But `catch` does not see it, every deferred release would have to consume one, and the whole API would have to leave `fails`. |

So the smallest state is **one pointer per call**. The nest level beside it has one use: after a trap inside a `subxact`, something must say what to roll back. Without it, PL/pgSQL's exception handler rolls back ours and the transaction is damaged (RAN, as a control).

**Soft-error calls** do not make an error wait, because Postgres promises a clean return. `pgood.input_text<T>(s)` uses `InputFunctionCallSafe` on 16 and later. On 15 there is no `ErrorSaveContext`, so it runs in a subtransaction. Functions that report by return value, such as `missing_ok` lookups, are ordinary results.

### 3.5 FATAL and PANIC

`FATAL` runs `proc_exit` on top of the live Blood frames and never returns. Exit callbacks may re-enter Blood, which is safe because the stack below is intact. `defer` does not run. `pgood.Log.emit` has no `Fatal` level. A caller who wants one uses `pgsys` and says so.

## 4. Traps

### 4.1 What happens

1. Blood records a code and a message of up to 1 KiB and calls `_longjmp` to the nearest `@export` boundary (VERIFIED, `cdylib_embed.blood`).
2. The runtime unwinds its own records first: held mutexes, box leases, arena scratch, interrupt mask. It does not run `defer` and does not free owned values.
3. The export returns zero. The entry point sees the code and calls `pgood_trapped`, which rolls back open subtransactions and leaves an error. It is raised.

```text
ERROR:  XX000: Blood trap: bounds_check: index 9 out of bounds for len 3
DETAIL:  in geo.nearest at src/geo.blood:142
HINT:  This is a bug in the extension, not in the query.
```

The raw message is `trap: bounds_check in rtp:rtp.state_add#fb57dc75... at src/rtp.blood:142: index 9 ...` (RAN). `pgood_trapped` removes every `#` followed by 64 hexadecimal digits, because a closure or a generic function is named by such a hash and it means nothing to a user (RAN, with the unstripped text as the control). Splitting the rest into the three lines above is not yet written. If it does not parse, the stripped text is used.

| Blood trap code | SQLSTATE |
|---|---|
| 7 `arena_out_of_memory`, 11 `heap_budget_exceeded`, 13 `host_memory_limit` | `53200` out_of_memory |
| all others (1 to 21 in `std/rt/mem.blood`) | `XX000` internal_error |

Integer overflow is deliberately not mapped to `22003`. A trap leaks and skips `defer`, so it must not look like a normal data error. Authors who expect overflow use checked arithmetic and fail with `pgood.NUMERIC_OUT_OF_RANGE`.

### 4.2 Traps that are not contained

| Case | Result | Defense |
|---|---|---|
| Trap in a closure passed to C | exit 101, and the postmaster restarts every session | D7: never pass one. `pgood check` rejects a closure argument to any `extern service`. |
| Trap while unwinding another trap | exit 101 (VERIFIED, `__blood_export_unwind_marked` clears the jump buffer) | None. Unwinding runs only runtime code. |
| A trap flagged `TRAP_FLAG_FATAL` | exit 101 (VERIFIED) | None. The runtime's own invariants are broken. |
| Stack overflow | `SIGSEGV` | Section 7.3. |

### 4.3 What a trap leaks

Owned Blood values in every frame that was skipped. It does not leak Postgres resources: the `ERROR` that follows cleans those up.

Reclaiming the Blood memory was considered:

| Option | Verdict |
|---|---|
| Free everything allocated since the frame began | Rejected. The runtime caches blocks, keeps an arena per thread and stores boxes that must survive. Nothing marks which is which. |
| Give each frame its own heap | Rejected. Blood has no allocator parameter on `Vec` or `str`. |
| **Count traps and report them** | **Chosen.** `pgood_runtime_stats()` returns traps and live Blood bytes. The first trap in a backend, and each power of ten after it, writes a `LOG` line suggesting the session be recycled. |

## 5. Subtransactions

### 5.1 API

```blood
pub fn subxact<T>(body: () -> T from { body } fails E) -> T needs { Xact } fails { Error, Aborted, E } {
    let s = Sub.begin()?            // context, owner and level of the caller; BeginInternalSubTransaction
    errdefer s.undo(false)          // roll back to the level, restore both, drop the waiting error
    let r = body()?
    s.commit()?                     // fails if an error was swallowed in the body
    r
}
```

The closure is called by Blood, never by C. This is the PgTry equivalent:

```blood
let status = try {
    pgood.subxact() { load(row)? }?
    "ok"
} catch {
    pgood.Error { .. } as e => if e.state() == pgood.UNIQUE_VIOLATION { "duplicate" } else { fail move e }
    pgood.Aborted { error } => fail move error
}
```

The test is inside the arm because Blood refuses a guard on a catch-all `catch` arm (RAN, `unsupported_pattern`).

There is no "catch without a subtransaction". pgrx offers one, and its safety depends on what the author does next.

- **It rolls back to a level, not by one step.** Failed C code may have left its own subtransaction open above ours (RAN, with one step as the control).
- **The owner is the caller's.** Inside nested subtransactions that is the outer one's, not the function's.
- **A failed commit rolls back**, because `errdefer` still covers it.
- **If the rollback itself fails**, the error stays and is raised in the end.

`subxact` tested row by row: row 1 inserted, an inner failure after row 2, then row 3, outer commit. Rows 1 and 3 survived and the owner was unchanged. A trap in an open subtransaction, 2,000 times under a PL/pgSQL handler, did no damage. After a `COMMIT` in a procedure, a `subxact` with a trap in it gives one error and a working session; before the rollback in `pgood_trapped`, `ROLLBACK` itself was `FATAL` (RAN).

### 5.2 A cancel is not swallowed (R17)

A loop that skips bad rows must not skip Ctrl-C or `statement_timeout`. Postgres has already cleared its flag when it raises the cancel. PL/pgSQL leaves `QUERY_CANCELED` and `ASSERT_FAILURE` out of `WHEN OTHERS` for this reason (VERIFIED, `exception_matches_conditions` in `pl_exec.c`).

`subxact` rolls such an error back, but leaves it waiting. The next `subxact` cannot start and fails with **`Aborted`**, a type of its own. The compiler then asks the author what to do with it:

```blood
for row in rows {
    try { pgood.subxact() { load(row)? }? } catch {
        pgood.Error { .. } => skipped = skipped + 1
        pgood.Aborted { error } => fail move error      // without this arm: non_exhaustive_match
    }
}
```

- The loop ended 1 to 3 ms after the timeout (RAN, [`cancel`](../../probes/runtime/cancel/), nine kinds of loop).
- A `catch { e => .. }` that looks at the error does not compile either, since the two types have no common fields (RAN).
- **Only a bare `_` drops it.** Such a loop runs to its own end, and then the cancel is raised. It can still be terminated, because starting a `subxact` looks for interrupts. That is the programmer's decision. An earlier version counted ignored errors in C and ended the loop with a trap.

`pgood.subxact_any` recovers from cancels too, for the rare caller that means it. `pgood.transaction` in a background worker (05 section 7) does the same, because a worker's loop is meant to outlive a failed iteration.

### 5.3 Limits

- **Locks and held interrupts do not survive a failed one** (2.5).
- **Parallel mode.** `BeginInternalSubTransaction` raises an error during a parallel operation in 15 and 16. From 17 it is allowed while no XID is assigned (VERIFIED, both). A function declared `parallel_safe` that uses `subxact` therefore fails on 15 and 16. The generator warns when a build targets either.
- **From 17, failure there is FATAL.** `BeginInternalSubTransaction` sets `ExitOnAnyError` in 17.11, 18.6 and 19rc1 (VERIFIED, `xact.c`). A failure inside it ends the session instead of returning an error.
- **Cost.** A subtransaction that writes consumes an XID, and more than 64 per transaction overflow the shared cache. The documentation says so next to `subxact`.

### 5.4 The SPI mode

SPI takes a `read_only` flag. PGOOD chooses it by the rule of pgrx (`Spi::is_xact_still_immutable`), with one correction: read-only until the transaction has an XID or has run a statement through SPI that writes, and not read-only from then on. **The test is `GetTopTransactionIdIfAny`, not `GetCurrentTransactionIdIfAny`.** The second reports only the current subtransaction (VERIFIED, `xact.c`), so after an insert outside a `subxact`, a count inside it would run read-only and return 0. 05's SPI probe ran both. So a function that inserts a row and then counts sees it (V5 showed that a fixed read-only flag would not). PGOOD adds no visibility rules of its own. 05 section 3 owns the API.

## 6. Memory contexts

### 6.1 API

`Context` and its anchors are defined in architecture section 4.3. This is the full surface.

| Operation | Wrapper class | Notes |
|---|---|---|
| `cx.child(kind) -> Context` | guarded | `kind`: `AllocSet`, `Small`, `Generation`, `Slab { chunk }`, `Bump` (17 and later) |
| `cx.set_ident(s)` | guarded | Copied into the context. Shown in `pg_backend_memory_contexts`. |
| `Mem.reset(mut cx)` | guarded | Rejected at compile time while a value from `cx` is live. |
| `Mem.delete(move cx)` | guarded | Use with `defer`. |
| `cx.reset()`, `cx.delete()` | guarded | Methods over the two above. `reset` must pass `mut cx` on; see below. |
| `cx.enter { ... }` | nothrow | Sets `CurrentMemoryContext` for raw calls. |
| `cx.alloc(n) -> std.ffi.MutPtr<u8>` | guarded | Raw block. Holding the pointer is safe; using it needs `std.Unsafe`. |
| `cx.copy_bytes(s: [u8]) -> [u8] from { cx }` | guarded | One copy in. |
| `cx.text(s) -> Text from { cx }` | guarded | One copy. 03 owns the builder that needs none. |
| `cx.used() -> u64` | nothrow | `MemoryContextMemAllocated`, for tests and limits. |

**`mut` on a parameter does not by itself end borrows.** Blood reads the callee's body, across packages: if the body never writes the parameter, views taken earlier still compile after the call. A service operation always counts as a write. So a method that invalidates memory must hand its `mut` parameter to a service operation, or write one of its fields. P10 shows it: `fn Context.reset(mut cx) { Mem.reset(mut cx) }` ends every borrow, and the same method written as `Mem.reset_at(cx.p)` lets a `Text` be read after the reset. `move` has no such gap: a borrowed value cannot be moved, whatever the body does. In this document the rule applies to `reset` and to every shim that takes the handle's address. `delete` and `keep_in` take `move`.

A context's name must be a static C string: `MemoryContextCreate` keeps the pointer. A name built in Blood would dangle, so the name is always `"pgood"` and the author's label goes in the identifier.

`Bump` on 15 and 16 falls back to `Generation`. That is the one place where the safe API hides a version difference, because the semantics are identical apart from `pfree`, which this API does not offer for either.

```blood
pub fn with_child<T>(cx: Context, body: Context -> T from { body } fails E) -> T
    needs { Mem } fails { Error, E }
```

`with_child` creates, switches, calls and deletes. It covers most uses. Returning a `Text` made in the child is refused with `view_escapes`; returning a number computed from it is accepted (RAN, both checked).

### 6.2 Per-row scratch

```blood
let scratch = cx.child(.Small)?
defer pgood.Mem.delete(move scratch)
for row in rows {
    let label = scratch.text(row)?
    out.push(label.as_str()?.len())
    pgood.Mem.reset(mut scratch)
}
```

This shape type-checks (RAN, against stubs). Keeping `label` past the reset is a `live_view` error (architecture A7, RAN).

### 6.3 Moving data

| From | To | How | Copies |
|---|---|---|---|
| Blood `str`, `Vec<u8>` | context | `cx.text(s)`, `cx.copy_bytes(s)` | 1 |
| Blood builder | context | build in place (03) | 0 |
| Postgres bytes | Blood view | `t.as_str()`, `t.as_bytes()` | 0 |
| Postgres bytes | Blood owner | `.to_owned()`, `.to_vec()` | 1 |
| context | another context | `t.copy_to(cx2)` | 1 |
| context | its parent | `MemoryContextSetParent` on the child, exposed as `cx.keep_in(parent)`, which takes `move cx` and returns the handle with its new anchor | 0 |
| Blood owner | context-managed | `Held<T>`, section 6.4 | 0: what it owns stays on Blood's heap |

**A Blood-owned buffer can never become a palloc chunk.** `pfree` and `repalloc` read a chunk header that `malloc` memory does not have. Handing Blood's buffer to Postgres as a `Datum` is therefore never offered, even where it would appear to work.

### 6.4 Blood state that outlives a call

A compiled regex, a parsed model, a scan's position or an aggregate's map must survive between calls. Blood offers no way to write an owned value through a raw pointer: `MutPtr.write` requires `Copy` (VERIFIED, `std/ffi/ptr.blood`). Three designs were drafted:

| Option | Verdict |
|---|---|
| A `std.hot` box named by a `u64` handle | Rejected. 65,536 slots per process, fewer than the groups of an ordinary hash aggregate, and a box whose guard trapped can never be freed (RUNTIME-P7). |
| 05's `Slot<T>` over that box | Rejected with it. |
| **`Held<T>`: the value's own bytes parked in palloc memory** | **Chosen**, for scans, caches, sessions, callback tables and aggregates. No limit, and nothing is stranded. |

```blood
@pg.state
pub struct Model { weights: Vec<f64>, names: Vec<str> }

@pg.fn(name: "score", stable, strict)
pub fn score(site: pgood.CallSite, x: f64) -> f64 needs { pgood.Mem } fails { pgood.Error } {
    let m = site.state<Model>() { load_model()? }?
    m.with { model => model.predict(x) }?
}
```

The generic accessor is ASSUMED (P13). TYPES-P2 ran the mechanism on five majors with a concrete type: 300,000 live states in one hash aggregate, each dropped once, and a trap in the middle of a step.

| Holder | Bound to | Typical use |
|---|---|---|
| `CallSite` | `fcinfo->flinfo->fn_mcxt` | per-query caches, `fn_extra` |
| `Session<T>` (`@pg.session`) | `TopMemoryContext`, slot in a generated static | per-backend caches |
| `Bound<T>` from `cx.bind(move v)` | any context | state for a scan or an aggregate |

The mechanism:

```c
typedef struct {
    MemoryContextCallback cb;
    uint32 kind;                /* which @pg.state type; checked on every access */
    uint32 state;               /* full, busy or empty */
    /* the bytes of an Option<T> follow, aligned for T */
} PgoodHeld;
```

`Held<T>` in Blood is the address of that block, and `Copy`.

- **Access takes and puts back.** `with` swaps the bytes with a local `.None`, runs the closure on the local, and swaps them back. At every moment exactly one place owns the value. 03 section 11.2 has the rules for doing this safely; the code is in the one minting file.
- **`kind` and `state` replace what `std.hot` checks.** A wrong type or a second access while the first is running is `XX000`, not a trap and not undefined behavior.
- **After a trap inside `with`** the block is empty. The value leaks. `CallSite` and `Session` build a new one; `Bound` and aggregates fail with `XX000`, "state lost after an earlier failure". The drop callback finds nothing, so there is no double free (RAN, TYPES-P2).
- **Dropping needs the concrete type**, and an `@export` cannot be generic. So glue has one `<ext>_drop_state(kind, addr)` per library, with an arm for each `@pg.state`, series, aggregate and callback-table state type. The reset callback calls it through the no-throw entry point.
- Dropping runs only compiler-generated code. No user-defined destructor was found in Blood, so the callback cannot call back into Postgres.
- **The state borrows nothing.** `park` requires `std.Storable`, which excludes views, so a `Text` cannot be cached by accident. Section 6.7 is the way to keep one.
- It relies on moving a value by copying its bytes, which Blood does not document. `std.hot` does the same. TYPES-P2 is a conformance probe for it.
- **State made in the postmaster** and used in a backend after `fork` RAN with a `std.hot` box (RUNTIME-P1), not with `Held` (RUNTIME-P19).

### 6.5 When Postgres aborts

| Memory | On `ERROR` |
|---|---|
| Blood values in live frames | Freed normally. The error arrives as a value and Blood unwinds itself. |
| `Held`, `Bound` | Freed by the callback when the context is deleted during cleanup. |
| palloc memory | Freed by its context. |
| Anything when Blood trapped | Blood owners leak (section 4.3). Contexts are still cleaned up. |

No PGOOD code needs a transaction callback to clean up Blood memory. Architecture P1 measured no growth in backend memory over 300,000 caught errors. P5 adds that no contexts are left behind.

### 6.6 Counting and limiting Blood memory

**Deferred until after the first release.** It is unproven on Linux, conflicts with sanitizers and only reports bytes. `pgood_runtime_stats()` starts with trap counts. The design is recorded because it worked.

Blood has no pluggable allocator, but PGOOD does the final link. An object file that defines hidden `malloc`, `calloc`, `realloc`, `free` and `posix_memalign` wins over libc for this library only. P8 did this on macOS (RAN):

- Live bytes returned to the same value after a 100 MB vector was freed.
- With a limit set, an oversized allocation became `ERROR 53200` and the backend carried on.
- 20,000 traps with a three-element vector showed **no** growth. Blood carves blocks of 32 and 64 bytes from 1 MiB chunks it gets from `mmap` (VERIFIED, `std/rt/slab.blood`), so `malloc` never sees them.

The design would therefore interpose `mmap` and `munmap` as well, and forward everything to the system.

| Option | Verdict |
|---|---|
| **Forward to the system, count, enforce a limit** | **Preferred**, with a GUC, `pgood.blood_memory_limit`, off by default. |
| Send `malloc` to a memory context | Rejected. The runtime allocates at moments when `palloc` is not allowed, such as critical sections, and a mistake corrupts both heaps. |
| Do nothing | Fallback if Linux needs more than the linker offers (P12). Then `pgood_runtime_stats()` omits bytes. |

This does not change architecture 4.1: `Vec` and `str` still never live in a context. It makes them visible.

### 6.7 Keeping a Postgres value

A scan that keeps the last key it saw needs a `Text` that outlives the call, and an anchored handle cannot be stored. The value and the context it lives in therefore have one owner. A state struct declares a place for the value, glue parks a block beside the state with a **child context of its own**, and the author's function gets a handle to it for the length of the call:

```blood
pub fn largest(mut last: Keep, t: Text) -> bool needs { Mem, Keeping } fails { Error } {
    let bigger = match Keeping.get(last) { .Some(old) => Mem.as_str(t)?.len > Mem.as_str(old)?.len, .None => true }
    if bigger { Keeping.set(mut last, t)? }      // resets the child context, copies `t` into it
    bigger
}
```

- `get` lends the value from the handle, and `set` is a service operation that takes the handle `mut`. So a value read before a `set` cannot be used after it, although the `set` freed it.
- Only glue makes a `Keep`, once per call, anchored to the context that the block lives in. It cannot be stored, returned or made by the author.
- Nothing is checked at run time. These are compile errors: using a value from `get` after a `set`, storing one, storing the `Keep`, returning it, and making one (`runtime/api`: CHECKED, not run in a server; RUNTIME-P22).
- An author with a different need copies the value into Blood memory, or keeps a raw pointer through `pgsys` and is responsible for it.

## 7. Interrupts, stack and signals

### 7.1 `Proc`

A loop that only computes needs interrupts and nothing else, so they have their own service:

```blood
pub service Proc {
    fn check_interrupts() fails { Error };
    fn check_stack() fails { Error };
}
```

A test provides `Proc.Fake`, and the loop runs under `blood test` with no server (P10).

### 7.2 Interrupts

```blood
pub fn check_interrupts() needs { Raw } fails { Error } {
    if pgsys.INTERRUPTS_PENDING_CONDITION() { pgsys.CHECK_FOR_INTERRUPTS()? }
}
```

- With nothing pending it is one C call, about 1 ns (section 11).
- Cancellation can also arrive in any guarded call that checks for it. It is an ordinary error, and it stays waiting (5.2).
- **What remains:** a loop that never checks cannot be canceled, as in C.
- **Do not read `InterruptPending` through `Ptr.read`.** It is `volatile` in C. Blood emits an ordinary load, which LLVM may move out of the loop. The same applies to every `volatile` global. Bindgen (01) must emit a C accessor for those, not a `@c_symbol`.
- Holding interrupts is `pgood.hold_interrupts() { ... }`, a Blood closure with a `defer`. An error zeroes the count, so after one the `defer` does nothing.

There is no safe API for critical sections. An `ERROR` inside one is a `PANIC`. So is a trap: `hand_over` passes it to `ThrowErrorData`, whose `errstart` promotes it (VERIFIED by reading, not run).

### 7.3 Stack depth

Recursive Blood code calls `Proc.check_stack()?` at each level. It then gets `54001` instead of a crash (RAN). Recursion through SQL is caught by Postgres's own checks (RAN), so entry points make none.

**This is not complete.** Blood allows a single stack frame of up to 16 MiB (VERIFIED, `MAX_STACK_FRAME_BYTES`), while Postgres keeps a margin of 512 KiB below the limit (VERIFIED, `STACK_DEPTH_SLOP`). A function with a large local array can jump past the guard. `pgood check` warns about local arrays over 64 KiB. The full fix is U5 upstream.

### 7.4 Signals

- A library build installs no signal handlers. Its undefined symbols include `sigprocmask` and `raise` but not `sigaction` or `sigaltstack` (RAN, `nm` on the archive).
- Postgres handlers are C and only set flags, so they may interrupt Blood code at any point.
- A Blood function is never installed as a handler. Background workers use the server's own `die` and `SignalHandlerForConfigReload` by name (05). Blood has `@c_fn(signal_safe: true)`, and PGOOD does not use it.
- `SIGQUIT` ends the process at once. Nothing in Blood runs.

## 8. Callbacks and hooks

Every entry from C has a generated entry point. Two kinds:

| Entry | On an error or trap | Services |
|---|---|---|
| SQL functions, triggers, planner and executor hooks, `_PG_init`, worker mains, `XACT_EVENT_PRE_COMMIT` | raise it | the core services, settings, `Raw`, and the `pgapi` services legal there (07 section 5.7) |
| Commit, abort and subtransaction-abort events, context reset callbacks, relcache and syscache invalidation, `on_proc_exit`, `before_shmem_exit`, `emit_log_hook` | never raise | `CallbackSafe`; none for `emit_log_hook` |

`pub bundle CallbackSafe = { Log }`. A callback that tries to run SPI does not compile, because nothing provides `Spi` (RAN).

The second kind uses `PGOOD_CALLBACK`. In place of `pgood_raise` it calls a Blood export that writes the error or trap at `WARNING` through an ordinary wrapper. RAN (P15), for a context callback that traps and one that fails, during a successful statement and during an abort.

**It puts the two interrupt counts back.** This is the one value that C restores. Raising an error sets both counts to 0, even if it is caught at once, and `AbortTransaction` calls such callbacks while it holds interrupts. Without the restore its own `RESUME_INTERRUPTS` fails an assertion (RAN, found by this probe). A trap skips every `defer`, so Blood cannot do it.

The reason for the split: an `ERROR` raised after the commit record is written becomes `PANIC`, "cannot abort transaction %u, it was already committed" (VERIFIED, `RecordTransactionAbort`).

### 8.1 While an error is in flight

**`finally` hooks need no C.** The rest of the hook chain is called through a wrapper, so its error reaches Blood as a value and waits. The body then runs with `CallbackSafe` only. An error of its own does not replace the first (2.4). Running such a body inside `PG_FINALLY` would lose the original error, because `pgood_catch` empties the error stack (V1). RAN (F1, `hooks`).

**`emit_log_hook`** runs inside `EmitErrorReport` with the message still on the stack, so nothing may be flushed there, and it may be called with no memory left. The body gets no Postgres service at all: it is pure Blood over a borrowed `LogEvent` and writes to a fixed buffer. No guarded wrapper is reachable, so `FlushErrorState` cannot run. Its entry point, `PGOOD_LOG`, touches nothing of Postgres's and forgets a trap without a report. The rest of the chain is called after Blood has returned, because a later hook may raise. RAN (P20). A hook that calls Postgres through a guard loses messages or crashes the backend (RAN, as the control).

### 8.2 Hooks

The previous hook pointer lives in a generated static with an accessor. The author receives a single-use `prev` value and calls it:

```blood
@pg.hook(ExecutorStart)
pub fn on_start(a: pgapi.ExecutorStart, move prev: pgapi.ExecutorStartPrev)
    needs { pgapi.chain } fails { pgood.Error } {
    prev.call(a)?
}
```

`prev.call` is a wrapper that calls the saved pointer or the standard function. An error from further down the chain arrives in Blood as a value, and `defer` works around it. If the author never calls `prev`, the standard behavior does not run; the generator warns when `prev` is unused. The types are generated for every hook in the headers (07 section 5.4); 05 section 5 owns the modes.

**Re-entry.** Nested entries form a stack of `PgoodCall`s through `outer`. Each is popped before anything is raised, so no jump leaves a dead one behind.

## 9. `_PG_init`

```c
void _PG_init(void) { PGOOD_ENTER(pg_init(), pgood_raise); }
```

The body is generated Blood. It defines settings, runs the author's `@pg.init` function and installs hooks, through wrappers.

- **It can run twice.** `internal_load_library` calls `_PG_init` before adding the library to its list, and does not call `dlclose` when it throws (VERIFIED, `dfmgr.c`). The next use runs it again with the same static variables. The body therefore records each finished step in a generated C static, and skips it the second time. Otherwise a second `DefineCustomIntVariable` fails with a confusing message, and a hook installed twice calls itself.
- **Hooks go last**, so a failed init leaves none behind.
- **SPI outside a transaction must fail before `SPI_connect`.** Otherwise the caught error leaves an entry on the SPI stack that no transaction end removes. In a preloaded library every backend inherited it and warned "transaction left non-empty SPI stack" (RAN, by accident, in P1). `Spi` tests `IsTransactionState()` and fails with `25P01`.
- In the postmaster there is no outer handler, so a rethrown error becomes `FATAL` and the server does not start. That is correct for `shared_preload_libraries`.

## 10. Processes, threads and libraries

### 10.1 Fork

P1 preloaded the library, allocated, created a `std.hot` box, trapped and recovered in the postmaster, then used the same box from a backend. It worked on all five majors (RAN, macOS). This answers architecture probe A14 for macOS.

Why it should hold on Linux (VERIFIED by reading, not run there):

- Blood identifies a thread by the address of a thread-local variable, not by `gettid`. That address is the same in the child, so boxes made in the postmaster stay owned.
- Library mode uses the general thread-local model, not `initial-exec` (`rt_tls_model`), so `dlopen` needs no reserved space.
- The runtime registers `pthread_atfork` only when lock debugging is on.

Two rules follow. Blood code in the postmaster must not start threads, and it must not draw random seeds that children would then share. Blood's maps use a fixed hash with no seed, so they are unaffected. Hostile keys can make them slow: use `std.SecureMap` for keys that come from users.

**Environment variables.** The runtime reads `BLOOD_RT_GUARD`, `BLOOD_RT_SCRUB`, `BLOOD_RT_NOCACHE`, `BLOOD_THREADS` and others from the server's environment on first use. They change behavior and speed. The test runner (06) uses `BLOOD_RT_SCRUB=1` deliberately. Production packaging notes tell operators not to set them.

### 10.2 Threads

A backend is single-threaded. `elog` and `palloc` assume it.

- `caps: []` keeps the author from holding `.Scheduler`, so `std.tasks` is unavailable. A root that provides `PoolTasks` under `caps: []` is refused with `service_wiring` (RAN, P11).
- If an extension declares `.Scheduler`, `pgood check` refuses unless `pgood.toml` sets `allow_threads = true`. Even then only pure code may run on a worker: `Mem`, `Spi`, `Xact`, `Log`, `Proc` and those of `pgsys` are not declared `shareable`, and Blood lets workers reach only `shareable` services.
- A wrapper called from another thread would use Postgres's globals at the same time as the backend. Nothing checks for it.
- Threads started by a third-party C library must block all signals. Otherwise a Postgres handler runs on them.

### 10.3 Several PGOOD extensions in one backend

Each library links its own copy of the runtime and of `pgood.c`, with its own `pgood_call` and trap record. The export list hides all of it. Architecture A4 ran two such libraries with nested calls and traps.

- **`--rt-prefix` is not needed.** It renames five host functions (VERIFIED, `cdylib_host_hooks_for`). The export list hides those and about 100 more. Using both would only mean a different `pgood.c` per extension.
- **State cannot be confused.** A `Held` block carries the kind number of the library that made it and is reached only through that library's statics or callbacks.
- **Settings.** PGOOD defines none of its own in the first release, so two libraries cannot collide. An extension that ships versioned libraries can collide with itself; 04 section 9 refuses the combinations that do (V6).
- **Cost.** Each library carries its own runtime. 06 measures the size.
- **On Linux**, a leaked symbol would bind across libraries because Postgres loads with `RTLD_GLOBAL` (VERIFIED, `dfmgr.c`). The final link must use a version script and `-Bsymbolic`. The export audit in architecture section 10 is what proves it.

### 10.4 Parallel workers

- A worker loads the library and runs `_PG_init` again unless it was preloaded. Blood state in the leader does not exist in the worker.
- Settings are copied by Postgres.
- Errors and traps in a worker reach the leader with SQLSTATE, Blood file and line, and `CONTEXT: parallel worker` (RAN on 18.6 with `debug_parallel_query`).
- `parallel_safe` on a function that uses `Session<T>` draws a generator warning. Each worker would have its own copy, which is right for a cache and wrong for anything else.
- **The worker may load a different build.** The leader keeps the library it mapped, and a worker opens the file as it is now. After a file was replaced, leader and worker ran different versions in one query (V7). Everything PGOOD sends between processes (serialized aggregate state, plan data, shared scan structs) starts with the library's build id, and a mismatch is `55000`, "extension was updated; reconnect".
- Sharing data between workers needs DSM and is 05's subject. Blood values never go into shared memory: they hold process-local pointers. Only `Copy` `@repr(C)` types may.

## 11. Performance

P9 ([`cost`](../../probes/runtime/cost/)), release build, best of five runs of 20 million calls. The Mac is a laptop with assertion-enabled servers, the Linux machine an x86-64 server without. Both cover five majors, and both were shared. RUNTIME-W14 measures properly.

| Path, ns per call | C frames, before (macOS, 18.6) | macOS | Linux |
|---|---|---|---|
| Entry point of a body that calls nothing outside Blood, over a bare C function | 4.7 | 2.4 to 2.8 | 6.4 to 6.8 |
| Same with a bounds check, so the trap boundary is armed | 8.5 | 5.8 to 6.7 | 13.6 to 14.6 |
| **Entry point of a body that can call Postgres, or uses a raw pointer** | not measured | 15.9 to 17.1 | 21.5 to 29.9 |
| One guarded call | 5.8 | 6.1 to 6.4 | 8.3 to 8.4 |
| One release: the test for a waiting error, and a guarded call | | 6.3 to 6.9 | 9.9 to 10.1 |
| One nothrow call | 1.0 | 1.0 | 1.5 |
| One interrupt check with nothing pending | 1.0 | 0.8 | 1.2 to 1.3 |

**The third row is what real functions pay.** Blood leaves out its export scope only for a body that provably calls nothing outside Blood (VERIFIED, `export_is_pure_leaf`). For the rest, `__blood_export_enter` looks up eleven thread-local variables one by one. That is about 9 ns, and only a change in Blood can remove it.

**With a change in Blood.** Three proposed changes to Blood (pull requests 4 to 6 on the maintainer's fork, not in a release) keep types that own nothing out of that scope, call C without a stub on Linux, and add `blood build --host-trap`. With that flag an entry links a small record in place of a jump buffer, and a trap calls the C function `blood_host_trap`, which takes the place of `pgood_trap`. [`cost`](../../probes/cost/) measures it whenever the compiler has the flag. x86-64 Linux, Postgres 18, one shared machine, through fmgr:

| ns per call | C | Blood 0.0.19 | with `--host-trap` | pgrx 0.20.1 |
|---|---|---|---|---|
| Return an argument | 1.7 | 7.9 | 3.1 | 6.8 |
| Own a value, `defer`, one guarded call | 11.2 | 48.2 | 24.6 | 34.6 |
| `get_typlen`, guarded | 25.4 | 58.3 | 35.7 | 37.1 |
| Count a letter in a text | 16.7 | 49.0 | 29.4 | 26.3 |
| Could call Postgres, does not | 2.2 | 22.2 | 11.7 | 6.7 |

The last two rows miss the goal of costing no more than pgrx. Most of the gap is the scope that Blood still enters when a body can hold a value that owns something, and `Error` owns strings. PGOOD builds with released Blood until the changes are merged.

Generating the bindings costs a build about 6 s for this umbrella of 22 headers: generator 2, bindgen 1, compiling the wrappers 2 to 3. For all headers, compiling takes 4 to 6 s. The result can be cached per server.

A guard costs about six times a plain call. So:

1. **Move work inside one guard.** Deforming ten columns is one batched wrapper, not ten.
2. **Keep the nothrow list short.** It pays off only for functions called per value: context switches, varlena headers, `DatumGet*`.
3. **Prefer Blood field reads to accessors.** They cost no call at all.
4. `PG_TRY` uses `sigsetjmp(buf, 0)`, so there is no system call (VERIFIED, `elog.h`).

A caught error costs more than before, since its text is copied into Blood. That path already includes an `ereport` and usually a rollback.

## 12. Known holes

| # | Hole | What the design does |
|---|---|---|
| H1 | A trap leaks Blood memory and skips `defer` | Rolls back subtransactions and lets `ERROR` clean up Postgres resources. Counts and logs. |
| H2 | A `defer` that restored something outside Postgres's knowledge (a C library's lock, a temporary file) is skipped by a trap | Documented. Bind such things to a context with `cx.bind`. |
| H3 | A trap in a closure passed to C kills the backend | Forbidden and linted. |
| H4 | A large single frame can skip the stack guard | Lint at 64 KiB. Upstream U5. |
| H5 | Recursion without `check_stack` crashes | Documentation, and a lint for directly recursive functions that take no `Proc`. |
| H6 | A function wrongly listed as nothrow jumps over Blood | Test builds detect it (06 section 10). The default is guarded. |
| H7 | Raw code can call a Postgres function by address without a guard | Raw calls through `CFn` are refused by lint. `pgsys` has a guarded `call_function_pointer` for each signature used. |
| H8 | An author's own C source can throw through Blood | Include `pgood.h` and use `PGOOD_WRAP`. Documented, not enforced. |
| H9 | Raw pointers can outlive their context | Inherent in R4. `CLOBBER_FREED_MEMORY` in assert builds finds many. |
| H10 | Blood's ownership checker is documented as incomplete | The rejection suite pins what we rely on. |
| H11 | An unrelated call can free memory behind a view | Every such API takes its lender by `move`, or by `mut` and passes it on as `mut` to a service operation (6.1, 03, 05). `mut` alone is not enough. |
| H12 | Changing a catalog, GUC or static variable and then trapping leaves it changed | Use the server's transactional mechanisms (`NewGUCNestLevel`), never `defer` alone. |
| H13 | An error swallowed in a no-throw callback may hide damage | Reported at `WARNING`. The alternative is `PANIC`. |
| H14 | `FATAL` skips every `defer` | Inherent. Nothing outside the process may depend on `defer`. |
| H15 | `setjmp` in a wrapper with values held in registers | Wrappers keep nothing across the jump. Reviewed once, in the generator. |
| H16 | `catch { _ => {} }` in a loop delays a cancel until the loop ends | Documented (5.2). It can still be terminated. |
| H17 | Code that goes on after a caught error, without `subxact`, runs on whatever the failure left | As in C. The error is raised in the end (2.4). |

## 13. Probes

`probes/run runtime` reproduces everything in the first table. Each program has controls that turn one rule off and show the failure it prevents.

Done, on five majors, macOS arm64 with assertions and Linux x86-64 without, Blood 0.0.19:

| ID | Question | Result, and program in `probes/runtime/` |
|---|---|---|
| RUNTIME-P1 | Does the runtime survive preload and `fork`, including a trap in the postmaster? | RAN: yes, and in 20 backends at once. `fork` |
| RUNTIME-P2 | What happens if saving an error fails? | RAN: contained with the nested guard. Control: without it, `defer` is skipped and the SQLSTATE is lost. `errors` |
| RUNTIME-P3 | Do nested subtransactions restore owner, context and data? | RAN: yes, also when C code left a subtransaction of its own open. `subxact` |
| RUNTIME-P4 | Trap in an open subtransaction under PL/pgSQL, 2,000 times | RAN: clean. Control: without the rollback the transaction is damaged. `subxact` |
| RUNTIME-P5 | Do recovered errors leak? | RAN: no stray contexts, in one call or in many. `errors`, `traps` |
| RUNTIME-P6 | Do Blood-raised detail and hint survive, with no format injection? | RAN: yes. `errors` |
| RUNTIME-P7 | Can Blood state live across calls and be freed by a context? | RAN: yes, also after an error or a cancel. A trap inside strands the box. `state` |
| RUNTIME-P8 | Can `malloc` be interposed at the final link? | RAN: yes. Slab blocks bypass it through `mmap`. `malloc` |
| RUNTIME-P9 | Cancel, stack limit, impossible allocation, call costs | RAN: `57014`, `54001`, `53200`; costs in section 11. Controls: unchecked recursion, and a 4 MiB local under `max_stack_depth = 7MB` (H4), kill the backend. `cancel`, `stack`, `traps`, `cost` |
| RUNTIME-P10 | Do the API shapes type-check, and is misuse refused? | RAN without a server: yes, with the expected codes, also for 3.4 and 5.2. Control: a `reset` that hands on only the address is accepted (6.1). `api` |
| RUNTIME-P11 | Does `caps: []` block the thread pool? | RAN (checked): yes. With the cap, the same program compiles. `library` |
| RUNTIME-P15 | Is a no-throw callback safe during abort, including a trap in it? | RAN: yes, a `WARNING` each. It found that the interrupt counts must be put back (8). `state` |
| RUNTIME-P16 | Does `COMMIT` in a procedure leave the call usable? | RAN: commit, `subxact`, trap gives the trap's error and a working session. `subxact` |
| RUNTIME-P20 | Can a Blood body serve `emit_log_hook` safely? | RAN: yes, with a trap in it as well. Control: a guarded call in the hook loses messages or crashes. `hooks` |
| F1, F10 | Does the first error survive a cleanup that fails, and a nesting counter an error? | RAN: yes, with a `defer` around the call of the chain. `hooks` |
| RUNTIME-P21 | If releases do nothing after an error, does the abort release everything? | RAN: yes, 11 kinds of handle in three situations, and in a worker without a transaction. Controls: calling through crashes, or loses a page on 19. `leftovers` |
| R17 | Does a cancel end loops that recover from errors? | RAN: within 3 ms on macOS, unless `_` drops it. `cancel` |

`errors`, `subxact`, `traps`, `state` and `fork` ran in dev and release builds, the others in release only.

Open:

| ID | Question | Smallest program | Expected | Fallback |
|---|---|---|---|---|
| RUNTIME-P12 | Do they hold on Linux arm64? | The same suite | same results | none needed so far |
| RUNTIME-P13 | Can `CallSite.state<T>` be generic over `Held` with a fallible closure? | The section 6.4 example | compiles, runs | glue generates one accessor per `@pg.state` type |
| RUNTIME-P14 | Does `errsave` through a wrapper work with `pg_input_is_valid` and `COPY ... ON_ERROR ignore`? | A type whose `parse` fails | soft failure on 16 and later | errors stay hard; documented |
| RUNTIME-P17 | Does a failed `_PG_init` recover on the next load? | Fail once, then succeed | one set of GUCs and hooks | refuse to load again in that backend |
| RUNTIME-P18 | Does LLVM hoist a Blood load of `InterruptPending`? | A loop that reads it; inspect the code | yes, which confirms the rule in 7.2 | the rule stays either way |
| RUNTIME-P19 | Does `Held` state made in the postmaster work after `fork`? | Park in a preloaded `_PG_init`; use and drop in two backends | independent, correct | build it in each backend on first use |
| RUNTIME-P22 | Does a kept value (6.7) survive from call to call, and go with its owner? | A set-returning function and an aggregate that keep the largest `text`, 100,000 rows, with a failure half way | right answer, no growth | a Blood copy |

## 14. Work items

| ID | Work | Depends on | Accepted when |
|---|---|---|---|
| RUNTIME-W1 | Clean up P1 to P11 and move them to `probes/runtime/` with negative controls | AR-1 | **done**: `probes/run runtime` |
| RUNTIME-W2 | `pgood.h`, `pgood.c`: wrap, enter, catch, raise. In the generator's prototype already | W1 | P1 to P6 pass on assert builds of five majors (replaces AR-4) |
| RUNTIME-W3 | `pgood_trapped` in Blood: message parser and SQLSTATE map | W2 | every trap kind has a test with the expected text |
| RUNTIME-W4 | `Error`, `Report`, `SqlState`, `hand_over`, encoding rules | W2, BINDINGS-W5 | every field round-trips in UTF-8, LATIN1 and SQL_ASCII databases |
| RUNTIME-W5 | The `pgood` skeleton: `Mem`, context kinds, `with_child`, `keep_in`, anchors (replaces AR-6) | W2, BINDINGS-W6 | the architecture 4.3 rejection table is a test; leaked contexts are counted after every test |
| RUNTIME-W6 | Take subtransactions out of the runtime: `level`, the rollback after a trap, and the `subxact` API. They become generated bindings whose types demand a commit or a rollback | W1 | no file of the runtime names them; the generated functions refuse a program that leaves one open; the interrupt probes still pass |
| RUNTIME-W7 | `Held`, `CallSite`, `Session`, `Bound`, `Keep` | W5, CODEGEN-W5 | P13; P22; 100,000 queries show no growth; no value is dropped twice or reused under a second type |
| RUNTIME-W8 | `Proc`, `hold_interrupts`, stack lints | W2 | cancel arrives within 100 ms in a loop that follows the rule |
| RUNTIME-W9 | No-throw entry point, `CallbackSafe` | W2 | P15 and P20 through the real API; a callback that needs `Spi` fails to compile |
| RUNTIME-W10 | `_PG_init` body with steps | W2, CODEGEN-W5 | P17 |
| RUNTIME-W11 | Soft errors both ways | W4 | P14, with the fallback tested on 15 |
| RUNTIME-W12 | `pgood_runtime_stats()`; later, the allocation counter and limit | W2, P12 | counts are right; later, bytes include slabs and the limit gives `53200` |
| RUNTIME-W13 | Two-library, parallel-worker and replaced-library suites | W2, TOOLING-9 | pass on every major and OS; V7 gives the build-id error |
| RUNTIME-W14 | Benchmarks for section 11 on a quiet machine, server without assertions | W2 | numbers recorded per release; a change over 20% needs a reason |
| RUNTIME-W15 | Fault injection: fail the Nth `palloc` inside every wrapper | W2, TOOLING-12 | no run skips a `defer`; the backend always answers afterwards, except that a fault inside `BeginInternalSubTransaction` on 17 and later must end the session |

### Test strategy

- **Every behavior has a negative control** where one is possible, as in P2. A suite that cannot fail proves nothing.
- **State check after each test**: nest level, `CurrentMemoryContext`, `CurrentResourceOwner`, `pgood_call == NULL`, holdoff counts, and no `pgood` contexts left.
- **W15 is the most important test here.** It is mechanical, covers wrappers nobody thinks about, and would have found the hole in P2.
- Runs use assert builds with `BLOOD_RT_SCRUB=1`, and one CI job uses Valgrind on Linux.

### Needed from other specs

| Spec | Need |
|---|---|
| 01 | Wrappers written with `PGOOD_WRAP`; which functions are nothrow; C accessors for `volatile` globals; SQLSTATE constants |
| 03 | Reads and builders expressed as nothrow or batched wrappers; lender rules for every borrowed type |
| 04 | The entry point templates in 2.1, and the ending in 3.2; `<ext>_drop_state`; `CallSite` as a non-SQL parameter; `@pg.state`, `@pg.session`; soft errors in input functions |
| 05 | Releases that ask `failed` first; which entries are no-throw; transaction control in procedures and workers |
| 06 | A version script on Linux; the state check in the test runner |

## 15. What earlier versions did

Behavior dropped on purpose when the logic left C:

| Dropped | Now |
|---|---|
| Calls after an error were refused | They run, as in C. The error is raised in the end. |
| A cancel ignored a thousand times became a trap | `Aborted` makes ignoring it explicit (5.2). |
| `55000` for `subxact` or SPI under a lock, locking a page twice, or advancing a scan at another nest level | Documentation. |
| Releases after an error ran, with the page, the owner, the interrupt counts and the replication slot repaired first | Releases do nothing (2.5). |
| Four saved errors with ids | Errors are copied into Blood in full. |
| A line `original error: ...` on a translated error | The author can add it with `Error.context`. |
| A stack check at every entry | Postgres's own (7.3). |
| Shims and entry points written by hand in each probe | Generated (2). |

Corrections to 00 that still hold: the copy of an error needs a guard of its own (2.2); the trap message goes to the stack before anything can run Blood (2.3); and `MemoryContextDelete` can throw (2.1). 4.1 there is right that Blood has no pluggable allocator, but the final link offers a way to observe it (6.6).
