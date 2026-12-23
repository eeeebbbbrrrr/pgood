# 02. Runtime and safety

This document specifies the code that stands between Postgres and Blood: how errors cross in each direction, what a trap does, how subtransactions and memory contexts work, how Blood state outlives a call, and what the Blood runtime does inside a backend. It serves R3 and R5, and supplies the lifetime machinery R6 builds on. It follows [00-architecture.md](00-architecture.md).

**Evidence.** Blood 0.0.19, source cited at commit `ffbc467`. Postgres source cited from 18.6 unless a version is given.

- **RAN**: compiled and executed on macOS arm64 inside Postgres built with assertions. "Five majors" means 15.19, 16.15, 17.11, 18.6 and 19rc1. Section 13 says what has a repeatable probe. Linux is untested, except for what [PROBES.md](PROBES.md) lists under P7.
- **VERIFIED**: read in source at the symbol cited.
- **ASSUMED**: neither. Each has a probe in [section 13](#13-probes).

`F1` to `F10` are the probes that checked the fixes made after the [review](90-review.md); results are in [PROBES.md](PROBES.md).

## 1. Decisions

| # | Decision |
|---|---|
| RT1 | Every shim belongs to one of four classes: guarded, cleanup, nothrow, batched. |
| RT2 | Saving a caught error is itself guarded. Without that, running out of memory while copying an error jumps over Blood. |
| RT3 | A frame keeps the last four errors and hands Blood an id, never a pointer. A stale id cannot dangle. |
| RT4 | "Aborted" is a flag plus a nest level. The level alone cannot be used, because it is 0 outside a transaction. |
| RT5 | A subtransaction token is its nest level. The shim saves the context and resource owner for each level. |
| RT6 | Blood never calls `ereport(ERROR)`. It returns an error value and the wrapper raises it. |
| RT7 | A trap is an `ERROR` with SQLSTATE `XX000`, or `53200` when Blood ran out of memory. |
| RT8 | Blood state that outlives a call is parked in palloc memory as `Held<T>` and dropped by a memory context callback. There is one mechanism for scans, caches, sessions and aggregates. |
| RT9 | Callbacks that must not throw get a separate wrapper and a smaller set of services. So does code that runs while an error is in flight. |
| RT10 | No Blood threads and no Blood signal handlers in a backend. |
| RT11 | Blood's allocator is never redirected into `palloc`. Interposing it to count bytes works on macOS and is deferred (6.6). |
| RT12 | A query cancel is not recoverable by `subxact` unless the author asks for it by name. |
| RT13 | A subtransaction or a query is refused while interrupts are held off, which is how every major marks a held LWLock or page lock. |

## 2. The C core

`runtime/c/frame.h` and `runtime/c/frame.c` are the only hand-written C in the runtime. The listings below are the code of [`probes/runtime/common`](../../probes/runtime/common/), shortened, which RAN on five majors with a control for each rule. The error-in-flight wrapper RAN in separate C (F1). Not yet run: `pgood_throw_trap`'s parser, the "original error" line, `CONTEXT` notes, and the nothrow variants.

### 2.1 The frame

```c
#define PGOOD_SAVED 4

typedef struct PgoodSaved {
    uint64      id;             /* never reused within a backend */
    int         sqlstate;       /* valid even when edata is NULL */
    bool        own;            /* raised by Blood, not by Postgres */
    ErrorData  *edata;          /* in cxt, or NULL if saving failed */
    MemoryContext cxt;          /* child of error_cxt, reset when the slot is reused */
} PgoodSaved;

typedef struct PgoodSub {       /* one open pgood.subxact */
    struct PgoodSub *prev;
    int           level;
    MemoryContext cxt;
    ResourceOwner owner;
    bool          had_slot;     /* a replication slot was already acquired */
} PgoodSub;

typedef struct PgoodFrame {
    struct PgoodFrame *prev;
    MemoryContext entry_cxt;    /* CurrentMemoryContext at entry */
    MemoryContext error_cxt;    /* child of entry_cxt, created on first error */
    ResourceOwner owner;
    LocalTransactionId lxid;    /* detects COMMIT inside a procedure */
    int           nest_level;
    bool          nothrow;      /* section 8 */
    bool          aborted;
    int           abort_level;  /* meaningful only when aborted; 0 is legal */
    bool          abort_sticky; /* a cancel: subxact does not clear it */
    TimestampTz   abort_time;   /* when that was */
    uint32        refused;      /* calls refused since then */
    uint64        abort_id;     /* the first error, or the cancel */
    uint64        ret_id;       /* the error Blood returned, set by hand_over */
    int           ret_state;    /* its SQLSTATE, in case it was evicted */
    uint32        nsaved;
    PgoodSub     *subs;
    PgoodSaved    saved[PGOOD_SAVED];
} PgoodFrame;

extern PgoodFrame *pgood_top;   /* per library, hidden */
```

`lxid` is `MyProc->lxid` through 16 and `MyProc->vxid.lxid` from 17 (VERIFIED, `storage/proc.h`). This is the only version test in `frame.h`.

### 2.2 Enter and leave

```c
static inline void
pgood_enter(PgoodFrame *f)
{
    Assert(CurrentMemoryContext != ErrorContext);   /* else use section 8.1 */
    check_stack_depth();                    /* may throw: nothing pushed yet */
    f->prev = pgood_top;
    f->entry_cxt = CurrentMemoryContext;
    f->error_cxt = NULL;
    f->owner = CurrentResourceOwner;
    f->lxid = PGOOD_LXID;
    f->nest_level = GetCurrentTransactionNestLevel();
    f->nothrow = false;
    f->aborted = false;
    f->abort_sticky = false;
    f->refused = 0;
    f->ret_id = 0;
    f->nsaved = 0;                          /* saved[] is not cleared */
    f->subs = NULL;
    pgood_top = f;
}

static inline void
pgood_leave(PgoodFrame *f, int32 rc)
{
    bool trapped = blood_last_trap_code() != 0;

    if (likely(!trapped && rc == 0 && !f->aborted && f->nsaved == 0)) {
        pgood_top = f->prev;
        MemoryContextSwitchTo(f->entry_cxt);
        return;
    }
    pgood_leave_slow(f, rc, trapped);
}
```

```c
pg_noinline void
pgood_leave_slow(PgoodFrame *f, int32 rc, bool trapped)
{
    char  msg[1024];                        /* Blood's own limit */
    int   code = blood_last_trap_code();
    int   floor = Max(f->nest_level, 1);
    bool  canceled = f->aborted && f->abort_sticky;

    if (trapped)
        strlcpy(msg, blood_last_trap_msg(), sizeof msg);

    pgood_top = f->prev;                    /* before anything that can throw */
    MemoryContextSwitchTo(f->entry_cxt);

    if (trapped || rc != 0 || f->aborted) {
        while (GetCurrentTransactionNestLevel() > floor)
            RollbackAndReleaseCurrentSubTransaction();
        MemoryContextSwitchTo(f->entry_cxt);
        if (PGOOD_LXID == f->lxid)
            CurrentResourceOwner = f->owner;
        if (trapped && !canceled)
            pgood_throw_trap(code, msg);
        if (rc != 0 && !canceled)
            pgood_throw_saved(f, f->ret_id, f->ret_state);
        pgood_throw_saved(f, f->abort_id, ERRCODE_INTERNAL_ERROR);
    }
    if (f->error_cxt)
        MemoryContextDelete(f->error_cxt);
}
```

The order matters:

1. **Copy the trap message to the stack, not to palloc memory.** Rolling back runs callbacks that may enter Blood and overwrite the trap record. Allocating before the pop would leave `pgood_top` pointing at a dead frame if the allocation failed.
2. **Pop before anything that can throw.**
3. **Never roll back below nest level 1.** `RollbackAndReleaseCurrentSubTransaction` on a top-level transaction is `elog(FATAL)` (VERIFIED, `xact.c`, all five majors). A background worker's frame is entered at level 0 and can leave at level 1.
4. **Roll back even if the transaction changed.** A procedure can commit, open a `subxact` and trap in it. Postgres refuses to commit while a subtransaction is active (VERIFIED, `_SPI_commit`, all majors), so the entry level is 1 whenever a commit was possible and the floor stays right. An earlier version skipped the rollback here and left the session stuck, with `ROLLBACK` itself `FATAL` (V4). With the rule above the next statement works (F4, RAN on five majors, with the old rule as the control).
5. **Do not touch the owner if the transaction changed.** After a `COMMIT` in a procedure, `f->owner` is freed memory.
6. **A cancel wins over whatever Blood returned, and over a trap.** Otherwise a function that catches a cancel and fails with an error of its own, or traps in its `catch`, hides the cancel, and a PL/pgSQL caller with `WHEN OTHERS` swallows it (RAN, both, with controls).

### 2.3 Shim classes

| Class | Guard | Runs in an aborted frame | Use |
|---|---|---|---|
| **guarded** | yes | no, it is refused (7.2) | every bound function by default |
| **cleanup** | yes | yes | `MemoryContextDelete`, `pfree`, `table_close`, subtransaction rollback |
| **nothrow** | no | yes | reviewed functions that cannot reach `ereport(ERROR)` and read nothing that an abort repairs (2.6) |
| **batched** | one for many operations | no | tuple deforming, array building |

`MemoryContextDelete` is not nothrow. It runs reset callbacks, and those are arbitrary code (VERIFIED, `MemoryContextCallResetCallbacks`). It still has to work inside a `defer` after an error, hence the cleanup class.

```c
#define PGOOD_TRY_(allow_aborted, owner_) \
    PgoodFrame *const _f = pgood_top; \
    MemoryContext const _cxt = CurrentMemoryContext; \
    ResourceOwner const _o = (owner_); \
    const uint32 _h = InterruptHoldoffCount, _q = QueryCancelHoldoffCount; \
    volatile int32 _rc = 0; \
    if (unlikely(_f->aborted) && !(allow_aborted)) return pgood_refuse(_f); \
    PG_TRY();
#define PGOOD_TRY()               PGOOD_TRY_(false, CurrentResourceOwner)
#define PGOOD_TRY_CLEANUP()       PGOOD_TRY_(true, CurrentResourceOwner)
#define PGOOD_TRY_XACT()          PGOOD_TRY_(false, NULL)   /* may end the transaction */
#define PGOOD_TRY_XACT_CLEANUP()  PGOOD_TRY_(true, NULL)
#define PGOOD_END() \
    PG_CATCH(); { pgood_catch(_f, _cxt, _o, _h, _q); _rc = 1; } PG_END_TRY(); \
    return _rc
```

What bindgen (01) generates for one function:

```c
int32
pgsys_table_open(Oid relationId, LOCKMODE lockmode, uint64 *out)
{
    PGOOD_TRY();
    *out = (uint64) table_open(relationId, lockmode);
    PGOOD_END();
}
```

Rules for generated shims:

- Arguments and results are C ABI scalars, addresses as `uint64`, or `(pointer, length)` pairs.
- A shim that can end the transaction or subtransaction it was entered in (`SPI_commit`, a `CALL` in non-atomic mode, 5.2) uses a `_XACT` macro. The owner it would restore may be freed memory.
- No local is modified between `PG_TRY` and `PG_CATCH` and read afterwards. Results go straight through out-parameters.
- `out` is not written on failure. Blood initializes it.
- The status is 0 for success, 1 for a caught or refused error, 2 for a soft failure (3.4) and 3 for "trap now" (5.1). The Blood side of every generated operation must trap on 3 before it looks at anything else.
- An Assert-only check, compiled into nothrow shims under `USE_ASSERT_CHECKING`, installs a handler that reports the function name at `PANIC` if it throws. That turns a wrong allowlist entry into a loud failure in CI.

### 2.4 Catching

```c
pg_noinline void
pgood_catch(PgoodFrame *f, MemoryContext cxt, ResourceOwner owner,
            uint32 holdoff, uint32 cancel_holdoff)
{
    PgoodSaved *s = pgood_slot(f);          /* evicts the oldest; never abort_id's */
    bool        sticky;

    pgood_top = f;                          /* inner frames died in the jump */
    s->sqlstate = geterrcode();

    /* PG_CATCH has already popped our handler. An error here would
     * jump to the caller's handler, over live Blood frames. */
    PG_TRY();
    {
        MemoryContextSwitchTo(pgood_slot_cxt(f, s));
        s->edata = CopyErrorData();
    }
    PG_CATCH();
    {
        s->edata = NULL;
    }
    PG_END_TRY();

    FlushErrorState();                      /* clears both errors if there were two */
    MemoryContextSwitchTo(cxt);
    if (owner)
        CurrentResourceOwner = owner;       /* 2.6 */
    InterruptHoldoffCount = holdoff;
    QueryCancelHoldoffCount = cancel_holdoff;
    sticky = s->sqlstate == ERRCODE_QUERY_CANCELED
        || s->sqlstate == ERRCODE_ASSERT_FAILURE;
    if (f->aborted && (f->abort_sticky || !sticky)) {
        f->abort_level = Min(f->abort_level, GetCurrentTransactionNestLevel());
        return;                             /* the first error stays in charge */
    }
    f->aborted = true;
    f->abort_level = GetCurrentTransactionNestLevel();
    f->abort_id = s->id;
    f->abort_sticky = sticky;
    f->abort_time = sticky ? GetCurrentTimestamp() : 0;
}
```

- **The first error stays in charge; only a cancel replaces it.** A cleanup-class call can fail in a frame that is already aborted. If the newer error took over, a failing `defer` would hide the reason for the cleanup, and after a cancel it would clear the sticky mark, so that the enclosing `subxact` swallowed the cancel (RAN, both, as controls).
- **`FlushErrorState` empties the whole stack.** That is right only when no error was in flight before the frame was entered. Section 8.1 covers the entries where one is.
- **The nested guard is required.** `CopyErrorData` calls `palloc` up to 20 times (VERIFIED, `elog.c`). P2 forced a failure there. With the nested guard the SQLSTATE survived and `defer` ran. Without it, `defer` was skipped and the SQLSTATE was replaced (RAN, both).
- **When saving fails** the wrapper raises the original SQLSTATE with the message "error detail was lost while the error was being saved".
- **The resource owner is restored**, to the one that was current when the shim was entered. `nextval` sets it to the top transaction's around a lock wait, without `PG_TRY`, so a lock timeout leaves it changed, and a `defer` could then not release its own pin (RAN, as a control). The frame's owner would be wrong inside `subxact` (RAN, as a control). The success path saves one pointer.
- **The holdoff counts are restored** because `errfinish` zeroes them on `ERROR` and says a handler inside a holdoff section must save them itself (VERIFIED, `errfinish`). Otherwise a Blood `defer` that resumes interrupts would underflow the count.

### 2.5 Why four saved errors

One slot is not enough: a `defer` that runs while an error is propagating may catch another. An unbounded list leaks, because a loop that recovers from a million bad rows stays inside one frame. Four covers one error in flight, one in cleanup and two held for comparison. **Each slot has its own memory context, and eviction resets it.** `FreeErrorData` is not enough: `CopyErrorData` allocates copies of the file name, function name and two message domains that `FreeErrorData` never frees (VERIFIED, `elog.c`, all five majors). P5 recovered 20,000 errors in one frame. With a context per slot the frame held 5 kB at the end; with `FreeErrorData` it held 3.2 MB.

An evicted error is raised with its SQLSTATE and the "detail was lost" message. The slot is gone by then, so `hand_over` has to pass the SQLSTATE along with the id (3.2).

### 2.6 What an abort would have repaired

Postgres code sets backend globals and lets the next abort repair them. We catch without aborting, so for a while those globals are wrong. The aborted frame limits who can notice: guarded calls are refused, and nothing but an abort at the right level lifts that. Only three things run in between: cleanup shims, nothrow shims, and Blood. **So an ordinary caught error needs no new refusal.** What matters is what those three read.

This list is every step of `AbortTransaction`, `AbortSubTransaction` and the error path of `PostgresMain`, compared across the five majors (VERIFIED). They differ in few steps: 15 has `AbortBufferIO`, 17 adds the transaction timeout, 18 asynchronous I/O and the type cache, 19 `WaitLSNCleanup` and `AtEOXact_RI`.

| State | Verdict |
|---|---|
| Memory context, resource owner, both holdoff counts | **Restored** by `pgood_catch`. |
| `PG_exception_stack`, `error_context_stack` | Restored by `PG_CATCH`. |
| `CritSectionCount` | Harmless: an error in a critical section is a `PANIC`. |
| `ActivePortal`, `PortalContext` | Harmless: every place that sets them restores them in `PG_CATCH`. |
| **Content lock on a page** | **Problem**, solved in the shims that unpin, lock and end a scan, below. |
| **Replication slot** | **Problem**, solved in `pgood_sub_rollback`: only `PostgresMain` releases it. |
| **User ID and security context**, GUC values and nest level, active snapshot, reindex and parallel mode | **Problem for getters only.** Before the abort they report the failed code's value (RAN for the user ID). A getter of such state is guarded, never nothrow. |
| Other LWLocks | Harmless if cleanup shims take none that failed code can hold. They stay held until the abort, with interrupts enabled. `table_close` and `UnlockRelation` take only the lock manager's own. |
| Wait for a heavyweight lock | Harmless. Cancel and lock timeout call `LockErrorCleanup` before they raise, and a deadlock clears the wait itself. Another error raised during the wait leaves it registered, and then a second wait would go wrong. **So a cleanup shim never waits for a heavyweight lock.** |
| SPI stack, active snapshot stack | Harmless. Our release pops the entry that failed code left on top, and the abort pops ours (RAN). `SPI_finish` also switches to the context that entry saved, so its shim restores the context. |
| GUC nest level, when released | Harmless: `AtEOXact_GUC(false, level)` also unwinds every level above. |
| `XLogBeginInsert` state, I/O batch mode (18 and later) | Harmless: a cleanup shim that needs them fails, is caught, and the abort releases what it held. |
| Pin-count waiter flag, condition variable sleep, buffer I/O in progress | Harmless until the abort: others wait for us, or the next sleep cancels the last. |
| Signal mask | Harmless. Only `SIGFPE` is thrown from a handler, and it stays blocked until the abort. Blood checks its own divisions. |
| Timeouts, wait event, progress, process title, `debug_query_string`, `QueryCancelPending`, JIT error handlers | Harmless: cosmetic, or an early timeout in a frame that is already failing. PL/pgSQL's exception blocks leave the same ones. |
| Triggers, portals, files, caches, combo CIDs, large objects, `NOTIFY`, parallel workers, logical decoding, dynahash scans | Harmless: used only through guarded calls, and undone at the right level. |

**A page left locked.** Failed code can throw while it holds the content lock of a page that Blood has pinned. Unpinning such a page fails an assertion. Without assertions, 15 to 18 recover, because the abort calls `LWLockReleaseAll`. In 19 the lock belongs to the pin, so dropping the last pin loses it, and **no session can lock that page again** (RAN on Linux), probably until a restart (ASSUMED). Nor does a subtransaction abort in 19 unlock a page that was pinned outside it (RAN). The shim must not take the lock of a live guard for a leftover. Postgres records the lock for the page, not for the pin, so with two pins of one page the unpin of the second sees the first guard's lock. An earlier version unlocked whatever was locked, and took it away (RAN, as a control).

**A page is only ever locked through a pin that outlives the lock. So if this is the backend's only pin of the page, no live code has it locked**, whoever wrote that code. And only dropping the last pin can lose a lock. The shim therefore needs no record of its own:

```c
if (content_locked(buf)) {      /* 19: BufferIsLockedByMe; before: LWLockHeldByMe */
    if (_f->aborted)
        return 0;               /* the abort releases the lock, then the pin */
#if PG_VERSION_NUM >= 190000
    if (only_pin(buf)) {        /* left by a failed subxact */
        HOLD_INTERRUPTS();      /* the count was restored, and unlocking lowers it */
        LockBuffer(buf, BUFFER_LOCK_UNLOCK);
    }
#endif
}
ReleaseBuffer(buf);
```

- **`only_pin`** calls `CheckBufferIsPinnedOnce` (16 and later) and catches its error. 15 has no such function and needs none: before 19 every abort unlocks all pages, so outside an aborted frame a locked page has a live owner. The call is made only when the page is locked.
- **Locking** a page that this backend has locked already would wait for itself, and no timeout ends that (RAN on Linux). The lock shim makes the same test. A leftover under the only pin is unlocked first. Anything else is an ERROR, `55000`. In 19 that also refuses a leftover on a page with two pins, because there the lock could be live.
- **Unlocking** runs for a live guard only. If failed code has already unlocked the page, the shim calls `RESUME_INTERRUPTS` instead, because `pgood_catch` restored the count (RAN).
- **Ending a scan, or clearing a slot, can drop a pin that PGOOD does not see.** A serialization failure is raised while the scan's page is locked (VERIFIED, `heap_prepare_pagescan`). In an aborted frame these shims do nothing and leave it to the abort (RAN for a table scan; the control loses the page in 19).
- **A scan is advanced only at the nest level it was opened at**, else `55000`. Postgres already refuses to move a table scan to another page there, because another owner is current (RAN). An index scan that stays on its page would get through, and could leave it locked in 19 (ASSUMED).

Checked against callers that hold a lock PGOOD did not take: C code or a second PGOOD library that has the page locked and calls in has a pin of its own, so the lock survives (RAN with C). A record of locked buffers was considered. It would miss exactly those locks, and a trap or an abort would leave stale entries.

**A slot.** `pg_replication_slot_advance` and `pg_logical_slot_get_changes` acquire a slot and can then fail. After a PL/pgSQL exception block the slot is still active in the next statement (RAN). `pgood_sub_rollback` releases a slot that was not held when the subtransaction began.

## 3. Errors in Blood

### 3.1 Types

These type-check against stub shims, and their tests pass (P10).

```blood
@derive(Copy, Eq) pub struct SqlState { pub packed: i32 }
pub const INVALID_TEXT: SqlState = SqlState { packed: 33685634 }   // generated from errcodes.txt

pub struct Report {
    pub message: str,
    pub detail: str = "",
    pub hint: str = "",
    pub context: Vec<str> = Vec.new<str>(),
    pub schema: str = "", pub table: str = "", pub column: str = "",
    pub datatype: str = "", pub constraint: str = "",
}

pub struct Error {
    priv state: SqlState,
    priv id: u64,                    // nonzero: a saved Postgres error
    priv own: Option<Box<Report>>,   // set: raised by Blood
    priv notes: Vec<str>,            // CONTEXT lines added on the way out
}
```

| Operation | Needs | Meaning |
|---|---|---|
| `Error.new(state, message)` | nothing | The common case. |
| `Error.of(state, Report { .. })` | nothing | Every field. |
| `e.state()` | nothing | Works for both kinds. |
| `Error.context(move e, line)` | nothing | Adds a `CONTEXT` line. |
| `pgood.Log.report(e) -> Report` | `Log` | Copies a saved error's text into Blood. |
| `pgood.Log.emit(level, report)` | `Log`, `fails { Error }` | `DEBUG` to `WARNING`, and `LOG`. |

`Error.new` needs no service, so a pure function can fail without gaining a `needs` row. The report stays in Blood memory until glue hands it over.

Adding context reads like this:

```blood
let n = try { parse(row)? } catch { e => fail Error.context(move e, "while reading row $i") }
```

A closure form, `context(|| "...") { ... }`, is not available. Blood closures forward a generic `fails E` and cannot name a concrete failure type (RAN, `syntax_error`), so the helper could not touch the error.

### 3.2 From Blood to Postgres

Glue ends every fallible body the same way. 04 section 5.1 owns the body's signature; the ending is:

```blood
        try {
            out = geo.places()?.word()
            0i32
        } catch {
            e => { pgood.hand_over(move e)
                1i32 }
        }
```

`hand_over` records the id and the SQLSTATE of the error in the frame's `ret_id` and `ret_state`, where `pgood_leave` reads them. With the id alone, an error that had been evicted came out as `XX000` (P5's control). So the body needs no extra parameter, and a function that catches one error and returns another still raises the one it returned. Notes are appended to that error's `context` by a small shim. For an error Blood raised, one shim, `pgood_raise`, takes every field as a `(pointer, length)` pair and stores a copy in `error_cxt`. Both shims have their own nested guard, like `pgood_catch`.

`pgood_throw_saved(f, id, sqlstate)`:

1. Finds `id` in `f->saved`. If it is not there, raises `sqlstate` with the "detail was lost" message.
2. If `edata` came from Postgres, calls `ReThrowError`. SQLSTATE, detail, hint, context and source location survive (RAN).
3. If it came from Blood, calls `ereport(ERROR)` field by field, always as `errmsg_internal("%s", ...)`. Text from Blood is never a format string. P6 raised a message, detail and hint containing `%s`, `%%`, `%m` and `%n`, and they printed literally.
4. If the frame aborted on a different error than the one Blood returned, adds a context line: `original error: 22012 division by zero`. Translating an error in a `catch` is legitimate, but the cause must not disappear.

Calling `ereport` rather than rethrowing a hand-built `ErrorData` matters for case 3: it runs the server's context callbacks, applies `log_min_error_statement` and fills in the location.

**Soft errors for free.** When an input function was called with an `ErrorSaveContext` in `fcinfo->context` (16 and later), the frame did not abort and there was no trap, the wrapper uses `errsave` and returns. An author's `parse` that fails with `pgood.Error` therefore works with `pg_input_is_valid` and `COPY ... ON_ERROR ignore` with no extra code. ASSUMED end to end (P14).

### 3.3 Text encoding

Blood strings are UTF-8. Server messages are in the database encoding.

| Direction | Rule |
|---|---|
| Blood to server | `pg_any_to_server` from UTF-8, inside the guard. If it fails, non-ASCII bytes become `?`. An error about an error is worse than a lossy message. |
| Server to Blood | `pg_server_to_any` to UTF-8. In a `SQL_ASCII` database, invalid sequences become U+FFFD. |
| NUL inside a Blood string | Replaced with `\0` as two characters. C would truncate the message. |

### 3.4 From Postgres to Blood

`?` is the whole interface. `Error.caught()` reads the id and SQLSTATE of the error that aborted the frame and copies no text, so a caught error costs one Blood struct.

An aborted frame returns the same error from every guarded call. Recovery needs a subtransaction (section 5). The exceptions are:

- **Soft-error calls.** `pgood.input_text<T>(s)` uses `InputFunctionCallSafe` on 16 and later. A soft failure returns status 2, fills a saved slot and does not abort the frame. On 15 there is no `ErrorSaveContext` (VERIFIED: absent from the headers), so the same function runs inside a subtransaction.
- **Functions that report by return value**, such as `missing_ok` lookups. These are ordinary results.

### 3.5 FATAL and PANIC

`FATAL` runs `proc_exit` on top of the live Blood frames and never returns. Exit callbacks may re-enter Blood, which is safe because the stack below is intact. `defer` does not run. `pgood.Log.emit` has no `Fatal` level. A caller who wants one uses `pgsys` and says so.

## 4. Traps

### 4.1 What happens

1. Blood records a code and a message of up to 1 KiB and calls `_longjmp` to the nearest `@export` boundary (VERIFIED, `cdylib_embed.blood`).
2. The runtime unwinds its own records first: held mutexes, box leases, arena scratch, interrupt mask. It does not run `defer` and does not free owned values.
3. The export returns zero. `pgood_leave` sees the code, rolls back open subtransactions and raises.

```text
ERROR:  XX000: Blood trap: bounds_check: index 9 out of bounds for len 3
DETAIL:  in geo.nearest at src/geo.blood:142
HINT:  This is a bug in the extension, not in the query.
```

The raw message is `trap: bounds_check in rtp:rtp.state_add#fb57dc75... at src/rtp.blood:142: index 9 ...` (RAN). `pgood_throw_trap` first removes every `#` followed by 64 hexadecimal digits, wherever it stands, because a closure or a generic function is named by such a hash and it means nothing to a user (RAN, with the unstripped text as the control). Then it parses the rest and uses the author's file name, which projection preserved. If it does not parse, the stripped text is used.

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
| **Count traps and report them** | **Chosen.** `pgood_runtime_stats()` returns traps, live Blood bytes and errors saved. The first trap in a backend, and each power of ten after it, writes a `LOG` line suggesting the session be recycled. |

## 5. Subtransactions

### 5.1 API

```blood
pub service Xact {
    fn begin() -> i32 fails { Error };
    fn commit(at: i32) fails { Error };
    fn rollback(at: i32);
}

pub fn subxact<T>(body: () -> T from { body } fails E) -> T needs { Xact } fails { Error, E } {
    let at = Xact.begin()?
    errdefer Xact.rollback(at)
    let r = body()?
    Xact.commit(at)?
    r
}
```

The closure is called by Blood, never by C. This is the PgTry equivalent:

```blood
let status = try {
    pgood.subxact() { load(row)? }?
    "ok"
} catch {
    e => if e.state() == pgood.UNIQUE_VIOLATION { "duplicate" } else { fail move e }
}
```

The test is inside the arm because Blood refuses a guard on a catch-all `catch` arm (RAN, `unsupported_pattern`).

There is no "catch without a subtransaction" API. pgrx offers one, and its safety depends on what the author does next.

**A cancel is not swallowed (R17).** `catch { _ => ... }` around a `subxact` also catches `57014`, and Postgres has already cleared the pending flag, so a loop that recovers from bad rows would ignore Ctrl-C and `statement_timeout`. PL/pgSQL leaves `QUERY_CANCELED` and `ASSERT_FAILURE` out of `WHEN OTHERS` for this reason (VERIFIED, `exception_matches_conditions` in `pl_exec.c`). Here the rollback happens, but the frame stays aborted: every later guarded call returns the cancel, and so does the wrapper, whatever Blood returned.

That is still not enough for a loop with no other end, because the loop catches each refusal as well. F3 missed this: its C stand-in left the loop by itself. In Blood, `loop { try { subxact() { .. }? } catch { _ => {} } }` spun until its own limit (RAN, the `patience` control). So **a cancel that is ignored becomes a trap.** After 1,000 refused calls, or more than 10 over at least a second, the shim returns status 3, on which the Blood side traps. The wrapper then raises `57014`, not `XX000`. The trap skips `defer` and leaks, which is acceptable for code that ignored a thousand errors. Section 7.2 has the shim.

`pgood.subxact_any` clears every error, cancels included, for the rare caller that means it, and even if an inner `subxact` saw the cancel first (RAN). `pgood.transaction` in a background worker (05 section 7) does too, because a worker's loop is meant to outlive a failed iteration.

### 5.2 Shims

```c
int32
pgood_sub_begin(int32 *at)
{
    PGOOD_TRY();
    if (InterruptHoldoffCount != 0)
        ereport(ERROR, (errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
                        errmsg("cannot start a subtransaction while a lock is held")));
    PgoodSub *s = MemoryContextAlloc(_f->entry_cxt, sizeof *s);
    s->cxt = _cxt;
    s->owner = CurrentResourceOwner;
    s->had_slot = MyReplicationSlot != NULL;
    BeginInternalSubTransaction(NULL);
    s->level = GetCurrentTransactionNestLevel();
    s->prev = _f->subs;
    _f->subs = s;
    MemoryContextSwitchTo(_cxt);
    *at = s->level;
    PGOOD_END();
}

static int32
pgood_sub_rollback_guarded(int32 at, bool any)
{
    bool had_slot = true;

    PGOOD_TRY_XACT_CLEANUP();
    while (GetCurrentTransactionNestLevel() >= at)
        RollbackAndReleaseCurrentSubTransaction();
    while (_f->subs && _f->subs->level >= at) {
        had_slot = _f->subs->had_slot;
        pgood_sub_pop(_f);                  /* restores cxt and owner */
    }
    if (MyReplicationSlot && !had_slot)
        ReplicationSlotRelease();           /* 2.6 */
    if (_f->aborted && _f->abort_level >= at) {
        if (_f->abort_sticky && !any)       /* any: called by subxact_any */
            _f->abort_level = at - 1;       /* now it belongs to the level outside */
        else
            _f->aborted = _f->abort_sticky = false;
    }
    PGOOD_END();
}

void
pgood_sub_rollback(int32 at, bool any)
{
    if (pgood_sub_rollback_guarded(at, any) != 0)
        pgood_top->abort_level = 0;         /* nothing can clear this mark now */
}
```

- **Rolling back to a level, not one step.** Failed C code may have left its own subtransaction open above ours. Rolling back a single level would undo that one and leave ours open.
- **The owner is saved per level.** Inside nested subtransactions, the inner one's caller is the outer subtransaction, not the frame. Restoring the frame's owner would register later pins with the wrong owner.
- **A cancel moves outward one level at a time.** An earlier version set the level to 0, after which an enclosing `subxact_any` could not clear it (RAN, as a control).
- **A failed commit rolls back**, because `errdefer` still covers it.
- **An error swallowed inside `body`** leaves the frame aborted, so `commit` returns the failure and the subtransaction rolls back. Swallowing works only at the `subxact` boundary.

- **No subtransaction while a lock is held.** A subtransaction abort calls `LWLockReleaseAll`, so an `ExclusiveGuard` or a page view would outlive its lock. A count kept by PGOOD's own lock shims goes stale when a trap skips the `defer` that lowers it, and misses locks that Postgres took. `InterruptHoldoffCount` does neither: every LWLock acquire raises it, page content locks raise it in all five majors (they stopped being LWLocks in 19), and `errfinish` zeroes it (F6, RAN on five majors). The cost is that `subxact` is also refused inside `hold_interrupts`. SPI makes the same check, because a query can run a PL/pgSQL exception block (05).

P3 inserted row 1, failed in an inner subtransaction after inserting row 2, then inserted row 3 and committed the outer one. Rows 1 and 3 survived and the owner was unchanged, on all five majors with assertions on. P4 trapped inside an open subtransaction 2,000 times under a PL/pgSQL handler with no damage.

### 5.3 Limits

- **Parallel mode.** `BeginInternalSubTransaction` raises an error during a parallel operation in 15 and 16. From 17 it is allowed while no XID is assigned (VERIFIED, both). A function declared `parallel_safe` that uses `subxact` therefore fails on 15 and 16. The generator warns when a build targets either.
- **From 17, failure there is FATAL.** `BeginInternalSubTransaction` sets `ExitOnAnyError` in 17.11, 18.6 and 19rc1 (VERIFIED, `xact.c`). A failure inside it ends the session instead of returning an error.
- **Cost.** A subtransaction that writes consumes an XID, and more than 64 per transaction overflow the shared cache. The documentation says so next to `subxact`.

### 5.4 The SPI mode

SPI takes a `read_only` flag. PGOOD chooses it by the rule of pgrx (`Spi::is_xact_still_immutable`), with one correction: read-only until the transaction has an XID or has run a statement through SPI that writes, and not read-only from then on. **The test is `GetTopTransactionIdIfAny`, not `GetCurrentTransactionIdIfAny`.** The second reports only the current subtransaction (VERIFIED, `xact.c`), so after an insert outside a `subxact`, a count inside it would run read-only and return 0. 05's SPI probe ran both. So a function that inserts a row and then counts sees it (V5 showed that a fixed read-only flag would not). PGOOD adds no visibility rules of its own. 05 section 3 owns the API.

## 6. Memory contexts

### 6.1 API

`Context` and its anchors are defined in architecture section 4.3. This is the full surface.

| Operation | Shim class | Notes |
|---|---|---|
| `cx.child(kind) -> Context` | guarded | `kind`: `AllocSet`, `Small`, `Generation`, `Slab { chunk }`, `Bump` (17 and later) |
| `cx.set_ident(s)` | guarded | Copied into the context. Shown in `pg_backend_memory_contexts`. |
| `Mem.reset(mut cx)` | cleanup | Rejected at compile time while a value from `cx` is live. |
| `Mem.delete(move cx)` | cleanup | Use with `defer`. |
| `cx.reset()`, `cx.delete()` | cleanup | Methods over the two above. `reset` must pass `mut cx` on; see below. |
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
| `Session<T>` (`@pg.session`) | `TopMemoryContext`, slot in a generated C static | per-backend caches |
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
- **Dropping needs the concrete type**, and an `@export` cannot be generic. So glue has one `<ext>_drop_state(kind, addr)` per library, with an arm for each `@pg.state`, series, aggregate and callback-table state type. The reset callback calls it through the no-throw wrapper.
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

**Deferred until after the first release.** It is unproven on Linux, conflicts with sanitizers and only reports bytes. `pgood_runtime_stats()` starts with trap and error counts. The design is recorded because it worked.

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

### 6.7 Keeping a Postgres value: `Kept<T>`

A scan that keeps the last key it saw needs a `Text` that outlives the call, and an anchored handle cannot be stored. `Kept<T>` is the storable form:

```blood
let k = cx.keep(t)?          // copies into cx unless already there; no anchor
let t = k.view(cx)?          // anchored to cx again, or an error if it is gone
```

A context address does not identify a context. A reset keeps the address, and Postgres reuses deleted `AllocSet` contexts, so a new context can have the old address (V3). `Kept<T>` therefore holds three words: the context, the datum and a **generation**.

- The first `keep` in a context registers a reset callback holding an id that is never reused in the backend, and adds it to a table of live ids in `frame.c`. Reset and delete both run the callback, which retires the id.
- `view` compares the id. A mismatch is `XX000`, "value outlived its memory context".
- F5 ran this on five majors: live before the reset, refused after it, and refused after a delete whose address was reused at once.
- Cost: one callback and one table entry per context that keeps something, and a lookup per `view`. A context used for one value at a time should use raw code or a Blood copy.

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

```c
int32
pgood_check_interrupts(void)
{
    if (likely(!INTERRUPTS_PENDING_CONDITION() && !pgood_top->aborted))
        return 0;
    {
        PGOOD_TRY();
        CHECK_FOR_INTERRUPTS();
        PGOOD_END();
    }
}

int32
pgood_refuse(PgoodFrame *f)                 /* any guarded call in an aborted frame */
{
    if (INTERRUPTS_PENDING_CONDITION())
        (void) pgood_check_interrupts_cleanup();    /* the same check, cleanup class */
    if (!f->abort_sticky)
        return 1;
    f->refused++;
    if (f->refused > 1000)
        return 3;                           /* Blood traps on 3 */
    if (f->refused > 10 && GetCurrentTimestamp() - f->abort_time > USECS_PER_SEC)
        return 3;
    return 1;
}
```

- **The fast path looks at the abort mark too.** Postgres clears its pending flag when it raises the cancel. A fast path that tests only the flag says "nothing pending" from then on, and `loop { try { check()? } catch { _ => {} } }` never ends (RAN, as a control).
- **A refused call still looks for interrupts.** Otherwise a loop in a frame that an ordinary error had aborted could be neither canceled nor terminated until it ended by itself (RAN, as a control).
- The fast path is one C call and three loads, about 1 ns (section 11).
- The probe [`cancel`](../../probes/runtime/cancel/) ran eleven kinds of loop under `statement_timeout`, and three also under `pg_cancel_backend` and `pg_terminate_backend`: checking, recovering with and without `subxact`, already aborted, failing in cleanup, translating the cancel, trapping, inside SPI, through a nested frame under PL/pgSQL, after an error with interrupts held, and slow. Ten ended within 110 ms of the timeout on the loaded machine of section 11, most of them within 30 ms. The slow one, 50 ms of work per round, took 1.0 to 1.2 s.
- **What remains:** a loop that makes no guarded call at all cannot be canceled, as in C.
- **Do not read `InterruptPending` through `Ptr.read`.** It is `volatile` in C. Blood emits an ordinary load, which LLVM may move out of the loop. The same applies to every `volatile` global. Bindgen (01) must emit a C accessor for those, not a `@c_symbol`.
- Cancellation can arrive in any guarded call that checks for it. That is already an ordinary error.
- Holding interrupts is `pgood.hold_interrupts() { ... }`, a Blood closure with a `defer`. A trap inside it is repaired by the `ereport` that follows, which zeroes the counts.

There is no safe API for critical sections. An `ERROR` inside one is a `PANIC`, and any trap becomes an `ERROR`.

### 7.3 Stack depth

Wrappers call `check_stack_depth()` before entering Blood. Recursive code calls `Proc.check_stack()?` at each level. P9 recursed without limit under that rule and got `54001` instead of a crash.

**This is not complete.** Blood allows a single stack frame of up to 16 MiB (VERIFIED, `MAX_STACK_FRAME_BYTES`), while Postgres keeps a margin of 512 KiB below the limit (VERIFIED, `STACK_DEPTH_SLOP`). A function with a large local array can jump past the guard. `pgood check` warns about local arrays over 64 KiB. The full fix is U5 upstream.

### 7.4 Signals

- A library build installs no signal handlers. Its undefined symbols include `sigprocmask` and `raise` but not `sigaction` or `sigaltstack` (RAN, `nm` on the archive).
- Postgres handlers are C and only set flags, so they may interrupt Blood code at any point.
- A Blood function is never installed as a handler. Background workers use the server's own `die` and `SignalHandlerForConfigReload` by name (05). Blood has `@c_fn(signal_safe: true)`, and PGOOD does not use it.
- `SIGQUIT` ends the process at once. Nothing in Blood runs.

## 8. Callbacks and hooks

Every entry from C has a wrapper. Three kinds:

| Entry | Wrapper | Services |
|---|---|---|
| SQL functions, triggers, planner and executor hooks, `_PG_init`, worker mains, `XACT_EVENT_PRE_COMMIT` | normal | the core services, settings, `Raw`, and the `pgapi` services legal there (07 section 5.7) |
| Commit, abort and subtransaction-abort events, context reset callbacks, relcache and syscache invalidation, `on_proc_exit`, `before_shmem_exit` | no-throw | `CallbackSafe` |
| `finally` hooks, `emit_log_hook` | error in flight | section 8.1 |

`pub bundle CallbackSafe = { Log }`. A callback that tries to run SPI does not compile, because nothing provides `Spi`. This is stronger than a run-time check and costs nothing.

The nothrow wrapper:

```c
void
geo_xact_callback(XactEvent event, void *arg)
{
    PgoodFrame f;
    int32      rc;

    if (event == XACT_EVENT_PRE_COMMIT) { /* normal wrapper instead */ }

    pgood_enter_nothrow(&f);                /* no check_stack_depth */
    rc = geo_body_on_xact((int32) event);
    pgood_leave_nothrow(&f, rc);            /* reports at WARNING, never throws */
}
```

`pgood_leave_nothrow` pops the frame, deletes `error_cxt` and emits the error or trap at `WARNING` inside a guard. If that fails too, it writes with `write_stderr` and carries on. `pgood_sub_begin` refuses when `f->nothrow` is set.

The reason for the split: an `ERROR` raised after the commit record is written becomes `PANIC`, "cannot abort transaction %u, it was already committed" (VERIFIED, `RecordTransactionAbort`).

### 8.1 While an error is in flight

Two entries run Blood when Postgres is already handling an error. `pgood_catch` would empty the error stack and lose it. With the normal wrapper the client received `errstart was not called` in place of the original error (V1), and an `emit_log_hook` crashed the backend on 15.19 (V2).

**`finally` hooks.** The C wrapper sets the original error aside first:

```c
    MemoryContext before = CurrentMemoryContext;
    PgoodSaved    saved = {0};

    PG_TRY();
    {
        call_chain(...);
    }
    PG_CATCH();
    {
        MemoryContextSwitchTo(before);      /* never leave ErrorContext current */
        pgood_save(&saved, before);         /* nested guard, as in 2.4 */
        FlushErrorState();
    }
    PG_END_TRY();
    geo_finally_body(saved.id != 0);        /* no-throw wrapper */
    if (saved.id != 0)
        pgood_rethrow(&saved);
```

The body runs in the no-throw wrapper with `CallbackSafe` only: after an error there is no usable transaction. An error or trap of its own becomes a `WARNING`, and the original is raised unchanged. F1 ran this on five majors.

**`emit_log_hook`.** It runs inside `EmitErrorReport` with the message still on the stack, so nothing there may be flushed, and it may be called with no memory left. The body gets no Postgres service at all: it is pure Blood over a borrowed `LogEvent`, and it writes to a fixed buffer that C hands on. No guarded shim is reachable, so `FlushErrorState` cannot run. A C flag stops the hook from calling itself. F2 ran a hook limited to a fixed buffer on five majors; the Blood form is RUNTIME-P20. An allocation that fails in Blood traps, and the wrapper then drops the output without reporting it.

### 8.2 Hooks

The previous hook pointer lives in a C static in glue, not in Blood. The author receives a single-use `prev` value and calls it:

```blood
@pg.hook(ExecutorStart)
pub fn on_start(a: pgapi.ExecutorStart, move prev: pgapi.ExecutorStartPrev)
    needs { pgapi.chain } fails { pgood.Error } {
    prev.call(a)?
}
```

`prev.call` is a guarded shim that calls the saved pointer or the standard function. An error from further down the chain arrives in Blood as a value, and `defer` works around it. If the author never calls `prev`, the standard behavior does not run; the generator warns when `prev` is unused. The types are generated for every hook in the headers (07 section 5.4); 05 section 5 owns the modes.

**Re-entry.** Nested entries form a stack of frames through `prev`. `pgood_catch` resets `pgood_top` to the frame that owns the guard, which discards inner frames that were jumped over.

## 9. `_PG_init`

```c
void
_PG_init(void)
{
    static uint32 done;                     /* one bit per stage */
    PgoodFrame f;
    int32      rc;

    if (!(done & 1)) { geo_define_gucs();  done |= 1; }
    pgood_enter(&f);
    rc = (done & 2) ? 0 : geo_body_init();
    pgood_leave(&f, rc);
    done |= 2;
    if (!(done & 4)) { geo_install_hooks(); done |= 4; }
}
```

- **It can run twice.** `internal_load_library` calls `_PG_init` before adding the library to its list, and does not call `dlclose` when it throws (VERIFIED, `dfmgr.c`). The next use runs it again with the same static variables. The stage bits stop a second `DefineCustomIntVariable`, which would fail with a confusing message, and a second hook installation, which would make the hook call itself.
- **Hooks go last**, so a failed init leaves none behind.
- **A guarded SPI call outside a transaction must fail before `SPI_connect`.** Otherwise the caught error leaves an entry on the SPI stack that no transaction end removes. In a preloaded library every backend inherited it and warned "transaction left non-empty SPI stack" (RAN, by accident, in P1). The shim tests `IsTransactionState()` and raises `25P01`.
- Each GUC definition gets its own bit in generated code. The sketch shows one.
- In the postmaster there is no outer handler, so a rethrown error becomes `FATAL` and the server does not start. That is correct for `shared_preload_libraries`.
- The transaction nest level is 0 here. P1 swallowed an error in a preloaded `_PG_init` and recorded `abort_level = 0` with `aborted = true` (RAN). An implementation that used the level as the flag would have lost it.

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

A backend is single-threaded. `elog`, `palloc` and the frame stack all assume it.

- `caps: []` keeps the author from holding `.Scheduler`, so `std.tasks` is unavailable. A root that provides `PoolTasks` under `caps: []` is refused with `service_wiring` (RAN, P11).
- If an extension declares `.Scheduler`, `pgood check` refuses unless `pgood.toml` sets `allow_threads = true`. Even then only pure code may run on a worker: `Mem`, `Spi`, `Xact`, `Log`, `Proc` and `Shim` are not declared `shareable`, and Blood lets workers reach only `shareable` services.
- Any shim called from another thread would find the wrong `pgood_top`. Assert builds check `MyProcPid` and the thread id in `PGOOD_TRY_`.
- Threads started by a third-party C library must block all signals. Otherwise a Postgres handler runs on them.

### 10.3 Several PGOOD extensions in one backend

Each library links its own copy of the runtime and of `frame.c`, with its own `pgood_top` and trap record. The export list hides all of it. Architecture A4 ran two such libraries with nested calls and traps.

- **`--rt-prefix` is not needed.** It renames five host functions (VERIFIED, `cdylib_host_hooks_for`). The export list hides those and about 100 more. Using both would only mean generating a different `frame.c` per extension.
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

P9 ([`cost`](../../probes/runtime/cost/)), release build, servers **with assertions**, one laptop. "Quiet" is one run on 18.6 during planning. "Loaded" is the lowest figure from several runs over five majors, 20 million calls each, on a machine with a load average near 50, where single runs were up to eight times higher. Treat all of it as orders of magnitude; RUNTIME-W14 measures properly.

| Path, cost per call | Quiet | Loaded |
|---|---|---|
| Wrapper and an empty Blood export, over a bare C function | 11 ns | 5 ns |
| Same with a bounds check, so the trap boundary is armed | 12 ns | 9 ns |
| One guarded shim call | 7.6 ns | 6 ns |
| One nothrow shim call | 0.8 ns | 1.0 ns |
| One interrupt check with nothing pending | not measured | 1.0 ns |

A guard costs about ten times a plain call. So:

1. **Move work inside one guard.** Deforming ten columns is one batched shim, not ten.
2. **Keep the nothrow list short.** It pays off only for functions called per value: context switches, varlena headers, `DatumGet*`.
3. **Prefer Blood field reads to accessor shims.** They cost no call at all.
4. `PG_TRY` uses `sigsetjmp(buf, 0)`, so there is no system call (VERIFIED, `elog.h`).

Not proposed: skipping the wrapper for functions the compiler can prove trap-free. It would save about 10 ns and require reading Blood's analysis of each function.

## 12. Known holes

| # | Hole | What the design does |
|---|---|---|
| H1 | A trap leaks Blood memory and skips `defer` | Rolls back subtransactions, restores the context, lets `ERROR` clean up Postgres resources. Counts and logs. |
| H2 | A `defer` that restored something outside Postgres's knowledge (a C library's lock, a temporary file) is skipped by a trap | Documented. Bind such things to a context with `cx.bind`. |
| H3 | A trap in a closure passed to C kills the backend | Forbidden and linted. |
| H4 | A large single frame can skip the stack guard | Lint at 64 KiB. Upstream U5. |
| H5 | Recursion without `check_stack` crashes | Documentation, and a lint for directly recursive functions that take no `Proc`. |
| H6 | A function wrongly listed as nothrow jumps over Blood | Assert builds detect it. The default is guarded. |
| H7 | Raw code can call a Postgres function by address without a guard | Raw calls through `CFn` are refused by lint. `pgsys` has a guarded `call_function_pointer` for each signature used. |
| H8 | An author's own C source can throw through Blood | Same rule as Postgres: include `frame.h` and use `PGOOD_TRY`. Documented, not enforced. |
| H9 | Raw pointers can outlive their context | Inherent in R4. `CLOBBER_FREED_MEMORY` in assert builds finds many. |
| H10 | Blood's ownership checker is documented as incomplete | The rejection suite pins what we rely on. |
| H11 | An unrelated call can free memory behind a view | Every such API takes its lender by `move`, or by `mut` and passes it on as `mut` to a service operation (6.1, 03, 05). `mut` alone is not enough. |
| H12 | Changing a catalog, GUC or static variable and then trapping leaves it changed | Use the server's transactional mechanisms (`NewGUCNestLevel`), never `defer` alone. |
| H13 | An error swallowed in a nothrow callback may hide damage | Reported at `WARNING`. The alternative is `PANIC`. |
| H14 | `FATAL` skips every `defer` | Inherent. Nothing outside the process may depend on `defer`. |
| H17 | C code of an author can leave other state changed that only an abort repairs, or that nothing does | The frame stays aborted until one runs. Section 2.6 covers what Postgres itself leaves. |
| H16 | Code that ignores a cancel a thousand times is ended by a trap, which skips `defer` and leaks | Intended (5.1). The alternative is a session that only `SIGKILL` can end. |
| H15 | `setjmp` in a wrapper with values held in registers | Wrappers and shims keep nothing across the jump. Reviewed once, in the generator. |

## 13. Probes

`probes/run runtime fixes` reproduces everything in the first table. Each program has controls that turn one rule off and show the failure it prevents.

Done. "Five majors" is 15.19 to 19rc1 with assertions, macOS arm64, Blood 0.0.19:

| ID | Question | Result, and program in `probes/runtime/` |
|---|---|---|
| RUNTIME-P1 | Does the runtime survive preload and `fork`, including a trap in the postmaster? | RAN, five majors: yes, and in 20 backends at once. `fork` |
| RUNTIME-P2 | What happens if saving an error fails? | RAN, five majors: contained with the nested guard. Control: without it, `defer` is skipped and the SQLSTATE is lost. `errors` |
| RUNTIME-P3 | Do nested subtransactions restore owner, context and data? | RAN, five majors: yes, also when C code left a subtransaction of its own open. `subxact` |
| RUNTIME-P4 | Trap in an open subtransaction under PL/pgSQL, 2,000 times | RAN, five majors: clean. `subxact` |
| RUNTIME-P5 | Do 20,000 recovered errors leak? | RAN, five majors. One frame: 5 kB held, after a fix (2.5). 20,000 frames: no stray contexts. Backend memory grew by 0 to 32 kB over 50,000 recovered errors, and by 1.6 MB over 50,000 traps. `errors`, `traps` |
| RUNTIME-P6 | Do Blood-raised detail and hint survive, with no format injection? | RAN, five majors: yes. `errors` |
| RUNTIME-P7 | Can Blood state live across calls and be freed by a context? | RAN, five majors: yes, also after an error or a cancel. A trap inside strands the box. `state` |
| RUNTIME-P8 | Can `malloc` be interposed at the final link? | RAN, five majors, macOS: yes. Slab blocks bypass it through `mmap`. The program has a glibc branch that has not run. `malloc` |
| RUNTIME-P9 | Cancel, stack limit, impossible allocation, call costs | RAN, five majors: `57014`, `54001`, `53200`; costs in section 11. Controls: unchecked recursion, and a 4 MiB local under `max_stack_depth = 7MB` (H4), kill the backend. `cancel`, `stack`, `traps`, `cost` |
| RUNTIME-P10 | Do the API shapes in sections 3, 5, 6.1, 6.2 and 7.1 type-check? | RAN without a server: yes, and seven misuses are refused with the expected code. Control: a `reset` that hands on only the address is accepted (6.1). `api` |
| RUNTIME-P11 | Does `caps: []` block the thread pool? | RAN (checked): yes. With the cap, the same program compiles. `library` |
| RUNTIME-P16 | Does `COMMIT` in a procedure leave the frame usable? | RAN, five majors: commit, `subxact`, trap gives the trap's error and a working session, in Blood and in the real frame. Control: `ROLLBACK` is `FATAL`. `subxact` |
| RUNTIME-P21 | Does what failed C code leaves behind break a `defer`, or anything after it? | RAN, five majors, and on Linux x86-64 without assertions, after three fixes (2.6, C14 to C16): owner, locked page with one pin and with two, scan, SPI, snapshot, user ID, replication slot. `leftovers` |
| R17 | Does a cancel end every loop that makes guarded calls? | RAN, five majors, after five fixes (5.1, 7.2, C7 to C11). `cancel` |

`errors`, `subxact`, `traps`, `state` and `fork` ran in dev and release builds, the others in release only.

Open:

| ID | Question | Smallest program | Expected | Fallback |
|---|---|---|---|---|
| RUNTIME-P12 | Do P1 to P11 hold on Linux x86-64 and arm64, glibc? | The same suite; interposition with a hidden `malloc` | same results | for `malloc`: `objcopy --redefine-sym`, then drop byte counts |
| RUNTIME-P13 | Can `CallSite.state<T>` be generic over `Held` with a fallible closure? | The section 6.4 example | compiles, runs | glue generates one accessor per `@pg.state` type |
| RUNTIME-P14 | Does `errsave` in the wrapper work with `pg_input_is_valid` and `COPY ... ON_ERROR ignore`? | A type whose `parse` fails | soft failure on 16 and later | errors stay hard; documented |
| RUNTIME-P15 | Is a nothrow callback safe during abort, including a trap in it? | An abort callback that traps | `WARNING`, transaction aborts cleanly | callbacks become C flags that Blood reads later |
| RUNTIME-P17 | Does a failed `_PG_init` recover on the next load? | Fail once, then succeed | one set of GUCs and hooks | refuse to load again in that backend |
| RUNTIME-P18 | Does LLVM hoist a Blood load of `InterruptPending`? | A loop that reads it; inspect the code | yes, which confirms the rule in 7.2 | the rule stays either way |
| RUNTIME-P19 | Does `Held` state made in the postmaster work after `fork`? | Park in a preloaded `_PG_init`; use and drop in two backends | independent, correct | build it in each backend on first use |
| RUNTIME-P20 | Can a Blood body serve `emit_log_hook` safely? | A hook that formats each message, under `log_min_messages = debug1`, with a trap in it | every message intact, no recursion | C-only log hook with a pattern list |

## 14. Work items

| ID | Work | Depends on | Accepted when |
|---|---|---|---|
| RUNTIME-W1 | Clean up P1 to P11 and move them to `probes/runtime/` with negative controls | AR-1 | **done**: `probes/run runtime fixes` |
| RUNTIME-W2 | `frame.h`, `frame.c`: enter, leave, catch, throw | W1 | P1 to P6 and F1 to F6 pass on assert builds of five majors (replaces AR-4) |
| RUNTIME-W3 | Shim macros, trap message parser and SQLSTATE map | W2 | every trap kind has a test with the expected text; 01 generates against the macros |
| RUNTIME-W4 | `Error`, `Report`, `SqlState`, `hand_over`, encoding rules | W2, BINDINGS-W5 | every field round-trips in UTF-8, LATIN1 and SQL_ASCII databases |
| RUNTIME-W5 | The `pgood` skeleton: `Mem`, context kinds, `with_child`, `keep_in`, anchors (replaces AR-6) | W2, BINDINGS-W6 | the architecture 4.3 rejection table is a test; leaked contexts are counted after every test |
| RUNTIME-W6 | `Xact`, `subxact`, `subxact_any` | W5 | P3 and P4, a C function that leaves its own subtransaction open, and the `cancel` probe through the real API: a loop of failing `subxact` calls stops within 100 ms of a cancel |
| RUNTIME-W7 | `Held`, `CallSite`, `Session`, `Bound`, `Kept` | W5, CODEGEN-W5 | P13; F5 through the Blood API; 100,000 queries show no growth; no value is dropped twice or reused under a second type |
| RUNTIME-W8 | `Proc`, `hold_interrupts`, stack lints | W2 | cancel arrives within 100 ms in a loop that follows the rule |
| RUNTIME-W9 | No-throw and error-in-flight wrappers, `CallbackSafe` | W2 | P15, P20 and F1; a callback that needs `Spi` fails to compile |
| RUNTIME-W10 | `_PG_init` template with stages | W2, CODEGEN-W5 | P17 |
| RUNTIME-W11 | Soft errors both ways | W4 | P14, with the fallback tested on 15 |
| RUNTIME-W12 | `pgood_runtime_stats()`; later, the allocation counter and limit | W2, P12 | counts are right; later, bytes include slabs and the limit gives `53200` |
| RUNTIME-W13 | Two-library, parallel-worker and replaced-library suites | W2, TOOLING-9 | pass on every major and OS; V7 gives the build-id error |
| RUNTIME-W14 | Benchmarks for section 11 on a quiet machine, server without assertions | W2 | numbers recorded per release; a change over 20% needs a reason |
| RUNTIME-W15 | Fault injection: fail the Nth `palloc` inside every shim | W2, TOOLING-12 | no run skips a `defer`; the backend always answers afterwards, except that a fault inside `BeginInternalSubTransaction` on 17 and later must end the session |

### Test strategy

- **Every behavior has a negative control** where one is possible, as in P2. A suite that cannot fail proves nothing.
- **State check after each test**: nest level, `CurrentMemoryContext`, `CurrentResourceOwner`, `pgood_top == NULL`, holdoff counts, and no `pgood` contexts left.
- **W15 is the most important test here.** It is mechanical, covers shims nobody thinks about, and would have found the hole in P2.
- Runs use assert builds with `BLOOD_RT_SCRUB=1`, and one CI job uses Valgrind on Linux.

### Needed from other specs

| Spec | Need |
|---|---|
| 01 | Shims written with the section 2.3 macros; the shim class of each function; a trap on status 3; C accessors for `volatile` globals; SQLSTATE constants |
| 03 | Reads and builders expressed as nothrow or batched shims; lender rules for every borrowed type |
| 04 | The ending in 3.2; `<ext>_drop_state`; `CallSite` as a non-SQL parameter; `@pg.state`, `@pg.session`; soft-error handling in input function wrappers |
| 05 | Which entries are nothrow; transaction control in procedures and workers |
| 06 | A version script on Linux; the state check in the test runner |

## 15. Corrections to the architecture, applied

00 now says what the last column says. The table stays because it records why.

| # | Architecture says | Problem | Correction |
|---|---|---|---|
| C1 | 3.4, 3.5: `aborted` holds the nest level, or 0 | The level **is** 0 in the postmaster, in a worker before its first transaction, and after commit. An error there would not mark the frame. P1 recorded exactly that. | Separate flag and level (2.1) |
| C2 | 3.5 step 3: roll back while the level is above `nest_level` | A frame entered at level 0 that leaves at level 1 would hit `elog(FATAL)` | Floor of 1 (2.2) |
| C3 | 3.3 step 2: the shim copies the `ErrorData` in the catch block | The copy can fail, and the handler is already gone. The error then jumps over Blood, breaking D4. P2 demonstrated it. | Nested guard (2.4) |
| C4 | 3.5 step 1: copy the trap message into `entry_cxt`, then pop | A failed copy leaves `pgood_top` pointing at a dead frame | Copy to the stack, pop, then allocate (2.2) |
| C5 | 3.4: nothrow shims delete contexts | `MemoryContextDelete` runs callbacks that can throw | A cleanup class (2.3) |
| C6 | 3.5: one `ErrorData *error` per frame | A second error during cleanup would overwrite the first | Four slots with ids (2.5) |

RUNTIME-W1 and a later audit corrected this document in turn. The first column says what it used to claim:

| # | This document said | Problem, each shown by a control | Correction |
|---|---|---|---|
| C7 | A cancel keeps the frame aborted, so a loop that recovers from errors ends | The loop catches the refusals too and never ends | Ignored refusals become a trap (5.1, 7.2) |
| C8 | `pgood_check_interrupts` tests only for pending interrupts | After the cancel it reports success; in a frame aborted earlier, neither cancel nor terminate is seen | It tests the abort mark, and refused calls look for interrupts (7.2) |
| C9 | The newest error takes over the abort mark | A cleanup failure after a cancel clears the sticky mark | The first error stays, a cancel replaces it (2.4) |
| C10 | The wrapper raises the error that Blood returned, or the trap | A translated cancel, or a trap after one, is caught by `WHEN OTHERS` | A cancel wins (2.2) |
| C11 | Rolling back sets a cancel's level to 0 | `subxact_any` around a `subxact` cannot clear it | The level moves out by one (5.2) |
| C12 | Eviction calls `FreeErrorData` | It leaks about 160 bytes per error | One context per slot (2.5) |
| C13 | An evicted error keeps its SQLSTATE | `hand_over` passed only the id | It passes both (3.2) |
| C14 | `pgood_catch` restores the context and the holdoff counts, and that is enough | `nextval` that hits a lock timeout leaves another resource owner, and a `defer` cannot release its pin | It restores the owner of the shim's entry (2.4) |
| C15 | `ReleaseBuffer` after a caught error needs nothing else | If the failed code had locked the page, 19 loses the lock, and no session can take it again. Unlocking whatever is locked is wrong too: with two pins of the page it takes a live guard's lock | It leaves both to the abort; in 19, after a failed `subxact`, it unlocks if this is the only pin (2.6) |
| C16 | A subtransaction abort undoes all that failed code did | It keeps a replication slot | `pgood_sub_rollback` releases it (5.2) |
| C17 | Any function that cannot throw may be nothrow | Before the abort, a getter such as `GetUserId` reports the failed code's value | Getters of state that an abort repairs are guarded (2.6) |

Additions rather than conflicts:

- `Proc` is a core service (7.1), and `CallbackSafe` is the bundle for no-throw entries (8).
- A14 is answered for macOS. Linux stays open as P12.
- 3.2 quotes about 35 ns for two wrappers and a guard. Measured separately, they are about 11 and 8 ns.
- 4.1 is right that Blood has no pluggable allocator. The final link offers a way to observe it (6.6).
