# 02. Runtime and safety

What stands between Postgres and Blood: how errors cross in each direction, what a trap does, how memory contexts work, how Blood state outlives a call, and what the Blood runtime does inside a backend. It serves R3 and R5, supplies the lifetimes that R6 builds on, and follows [00-architecture.md](00-architecture.md).

**Evidence.** Blood at the commit that [`tool/blood/pin`](../../tool/blood/pin) names; its source is cited at `ffbc467` (0.0.19), and `--host-trap` at the pin. Postgres source cited from 18.6 unless a version is given.

- **RAN**: compiled and executed inside Postgres on five majors, 15 to 19. On macOS arm64 the servers have assertions; on Linux x86-64 they do not. Section 13 names the programs.
- **VERIFIED**: read in source at the symbol cited.
- **ASSUMED**: neither. Each has a probe in [section 13](#13-probes).

## 1. Decisions

| # | Decision |
|---|---|
| RT1 | C holds no logic, and generators write all of it: wrappers, entry points, and one fixed helper of about 40 statements. |
| RT2 | Saving a caught error is itself guarded. Without that, running out of memory while copying an error jumps over Blood. |
| RT3 | A caught error waits, and is raised when Blood returns, unless the author says by name that it was dealt with. This is one pointer per call, because Blood's types cannot express it (3.4). |
| RT4 | Nothing is refused after an error, and nothing is repaired. Releases that an abort does anyway are skipped. Postgres's abort cleans up. |
| RT5 | **The runtime knows no Postgres subsystem.** It has errors, memory contexts, and nothing else of Postgres's. Subtransactions, SPI, locks and the rest are generated bindings. |
| RT6 | Blood never raises. It leaves an error for the entry point, which raises it when no Blood frame is left. |
| RT7 | A trap is an `ERROR` with SQLSTATE `XX000`, or `53200` when Blood ran out of memory. |
| RT8 | Blood state that outlives a call is parked in palloc memory as `Held<T>` and dropped by a memory context callback. There is one mechanism for scans, caches, sessions and aggregates. |
| RT9 | Callbacks that must not throw get a separate entry point and a smaller set of services. |
| RT10 | No Blood threads and no Blood signal handlers in a backend. |
| RT11 | Blood's allocator is never redirected into `palloc`. |
| RT12 | Recovering from an error does not recover from a query cancel. That takes another function, by name. |
| RT13 | Misuse that types cannot catch is documented in one sentence. There is no run-time check for it. |

## 2. The C core

**The generators write the C.** Nobody writes any by hand, for Aorta or for an extension. There are three kinds:

| C | Written by | Decides anything? |
|---|---|---|
| Wrappers of functions, macros and globals | bindgen, from the headers ([01](01-bindings.md)) | no |
| Entry points | the glue generator, from annotations ([04](04-codegen-and-schema.md)) | no |
| `aorta.h` and `aorta.c` | emitted unchanged with every extension | only how to catch and raise |

[`aorta.h` and `aorta.c`](../../runtime/c/) are about 110 lines with comments. All of it RAN, over bindings made by the prototype generator.

### 2.1 Wrappers and entry points

**A wrapper** is this, for each Postgres function, macro or global that can raise:

```c
ErrorData *pgsys_table_open(uint32 a0, int32 a1, uint64 *ret) { AORTA_WRAP(*ret = (uint64) table_open(a0, a1)); }

#define AORTA_WRAP(...) \
    MemoryContext const cxt_ = CurrentMemoryContext; \
    PG_TRY(); { __VA_ARGS__; } PG_CATCH(); { return aorta_catch(cxt_); } PG_END_TRY(); \
    return NULL
```

- The result is NULL, or the caught error. `ret` is not written on failure; Blood initializes it.
- **Nothrow**: what is proved unable to raise (01 section 7.2) gets a plain call that returns its value. So does a macro or a `volatile` global that only reads.
- `MemoryContextDelete` is guarded. It runs reset callbacks, and those are arbitrary code (VERIFIED, `MemoryContextCallResetCallbacks`).

**An entry point** is this, for each function or callback that Postgres calls. It is the template for CODEGEN-W4 and W5. `tool/schema` writes those of annotated functions, and `tool/bindgen` those of hooks and other callbacks (07, section 5.4), where the inferred answer to "may it raise?" picks `AORTA_ENTER` or `AORTA_CALLBACK`.

```c
extern int32 sql_add(int32, int64);                 /* the Blood export */
PG_FUNCTION_INFO_V1(add);
Datum
add(PG_FUNCTION_ARGS)
{
    Datum ret = 0;

    AORTA_ENTER(ret = Int32GetDatum(sql_add(DatumGetInt32(fcinfo->args[0].value), DatumGetInt64(fcinfo->args[1].value))), aorta_raise);
    return ret;
}

void entry_dropped(void *arg) { AORTA_CALLBACK(callback_dropped((uint64) arg)); }   /* must not raise */
void _PG_init(void)           { AORTA_ENTER(pg_init(), aorta_raise); }
PGDLLEXPORT void worker_main(Datum arg) { AORTA_ENTER(main_worker_main(arg), aorta_raise); }
```

- **Arguments and results go by value.** Each SQL type has one C conversion. A type held by reference goes as its `Datum`, and Blood detoasts it, because `CALL` must not raise.
- A nullable argument adds its flag, `fcinfo->args[i].isnull`. A nullable result adds an `int32 *` that is copied to `fcinfo->isnull`. The probes needed neither.
- A Blood body that reads `fcinfo` itself, or calls Postgres, pays for more of Blood's export boundary (section 11).
- **Every Blood export is in the glue package.** Blood emits the exports of the package it builds and not those of its dependencies, and Blood code may not call an export (`service_wiring`; RAN). So `aorta` supplies plain functions, and glue holds the exports, `aorta_trapped` and `aorta_report` included.

```c
typedef struct AortaCall {      /* one call from Postgres into Blood */
    struct AortaCall *outer;
    ErrorData *error;           /* raised when Blood returns */
    sigjmp_buf *back;           /* where a trap goes in an entry point that must not raise */
    bool trapped;               /* a trap here is not reported, or not again */
} AortaCall;

#define AORTA_ENTER(CALL, FAILED) \
    AortaCall c_ = {aorta_call}; \
    aorta_call = &c_; \
    CALL; \
    if (unlikely(c_.error)) { FAILED(); } \
    aorta_call = c_.outer
```

Blood decides what waits in `error`, and C only raises it. `AORTA_CALLBACK` is the same with `aorta_report`, a Blood export, in place of `aorta_raise`. It also puts back the two interrupt counts (8), and a trap in it jumps back to it instead of raising (2.3). `AORTA_LOG` is for `emit_log_hook` alone (8.1).

`aorta.c` also holds `uint64 aorta_slot[3]`. Through its first two words Blood borrows bytes at an address (00 section 4.4). The third is 1 once Postgres has said that the database is UTF-8, so that it is asked once for each process.

### 2.2 Catching

```c
ErrorData *
aorta_catch(MemoryContext cxt)
{
    static ErrorData lost = { .elevel = ERROR, .message = "error detail was lost ...", ... };
    ErrorData *volatile e = &lost;

    lost.sqlerrcode = geterrcode();
    PG_TRY();
    {
        MemoryContextSwitchTo(AllocSetContextCreate(ErrorContext, "aorta error", ...));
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

**The resource owner and the interrupt holdoff counts are not restored.** Only releases would need it, and they do not run after an error (2.5).

### 2.3 Raising

```c
void
blood_host_trap(int32 code, const char *msg)         /* Blood calls this on a trap */
{
    AortaCall *c = aorta_call;

    if (!c->trapped) {
        c->trapped = true;
        aorta_trapped(code, msg, strlen(msg));      /* Blood */
    } else if (!c->error)               /* it trapped as well */
        c->error = &twice;              /* a static ErrorData */
    if (c->back)
        siglongjmp(*c->back, 1);
    aorta_raise();
}

void
aorta_raise(void)
{
    ErrorData *e = aorta_call->error;

    aorta_call = aorta_call->outer;
    if (e->assoc_context)               /* freed with the copy that ReThrowError makes */
        MemoryContextSetParent(e->assoc_context, ErrorContext);
    ReThrowError(e);
}
```

The questions that could have forced more C, each answered by a program that ran. [`runtime/tests`](../../runtime/tests/) keeps the checks of our own code:

- **After a trap, can C call Blood again?** Yes. Blood has unwound its own records up to the entry point before it calls C (VERIFIED, `__blood_export_unwind`). `aorta_trapped` is ordinary Blood: it chooses the SQLSTATE, builds the text and leaves an error.
- **What if that traps too?** Blood calls `blood_host_trap` again, which finds `trapped` set and takes a fixed error (RAN, forced, in a function and in a callback).
- **What if the entry must not raise?** `AORTA_CALLBACK` and `AORTA_LOG` set `back`, and the trap jumps there. A callback then reports the error at `WARNING`. If that report traps as well, the callback ends. The log hook reports nothing (RAN, all of them; [`hooks.blood`](../../runtime/tests/src/hooks.blood)).
- **Can Blood do the work of `aorta_raise` before it returns?** No. The context must move under `ErrorContext` last, because any flush in between would free it. An error that the body swallowed reaches no Blood code at the end.
- **Is a live Blood frame ever below a jump?** No. Wrappers jump only to themselves. An error is raised after Blood has returned. A trap abandons the frames of its own entry point, which are dead, and lands in the wrapper that called it or in `back`.
- **What if `ReThrowError` runs out of memory?** Postgres keeps a reserve in `ErrorContext` for that, and no Blood frame is there to be harmed.

**This needs `blood build --host-trap`**, which no release has yet ([how to get it](../../tool/blood/README.md)). Without it a trap returns zero to C, and every entry point pays for a jump buffer and for thread-local lookups (section 11).

### 2.4 What Blood does

Everything else is about 150 lines of Blood, [`error.blood`](../../runtime/aorta/error.blood), which generated wrappers use, and [`raise.blood`](../../runtime/aorta/raise.blood), over the same generated bindings that anyone can call.

- `ok(e)` turns a wrapper's result into `fail Error`, and leaves the `ErrorData` waiting.
- **The first error waits, and only a cancel replaces it.** A `defer` can fail while an error is on its way out. If the newer error took over, the reason for the cleanup would be lost. A cancel must win, or a translated cancel would be swallowed by a caller's `WHEN OTHERS` (RAN, both, as controls).
- `hand_over(e)` runs at the end of a body that fails. An error that Blood made or translated replaces the waiting one, except a cancel.
- `recover` and `discard` end the wait (5).
- If Blood returns normally while an error waits, the entry point raises it. So `catch { _ => 0 }` around a failed query does not hide the failure (RAN).

**Later calls are not refused.** They run on whatever the failure left, as C code after a bare `PG_CATCH` does.

**These rules are checked in every state (AR-12).** [`crossing.blood`](../../runtime/tests/src/crossing.blood) is a model of them for Blood's `verify` package. In up to three nested calls the program may do anything in any order: call a function that fails or is canceled, call Blood again through C as a function, a callback or the log hook, make an error of its own, recover, discard, ignore, return, fail, trap, and trap again while the trap is reported. All 33,160 states keep four promises:

1. A cancel is raised in the end, unless it was discarded by name.
2. Any other error is raised in the end, unless someone recovered.
3. Nothing is raised that nobody owes.
4. Nothing is raised out of a callback or the log hook. An error or a trap in a callback becomes a warning, and a trap in the log hook leaves Postgres's error stack alone.

Six broken variants are each caught. The model then writes a script for each of the 5,414 steps possible in up to two calls, and the real wrappers, entry points and runtime answer all of them as the model does. When a rule is broken in the real code, 204 to 692 answers differ (RAN, five majors).

### 2.5 Cleanup belongs to the abort

Between a caught error and the abort, Postgres's state is what the failed code left. Page locks may be held, the resource owner may be another one, and the interrupt count is 0. **So a release that the abort would do anyway does nothing while an error waits:**

```blood
fn unpin(b: Buffer) needs { std.Unsafe, pgsys.Headers, aorta.Core } { if !failed() { try { pgsys.ReleaseBuffer(b.id)? } catch { _ => {} } } }   // a failure here waits, like any other
```

`failed` is one load behind a call. The alternative was to call through, as C and pgrx do. It is wrong for ordinary code with one pin and one lock (RAN, each as a control):

- Unpinning a page that failed code left locked fails an assertion. On 19 without assertions, **no session can lock that page again**.
- Resuming interrupts, or unlocking a page, takes the count below zero after `errfinish` has zeroed it. That is an assertion failure, or a session that never sees a cancel.

**This is for releases only.** A function that is itself an abort, such as `RollbackAndReleaseCurrentSubTransaction` or `AbortCurrentTransaction`, must run while an error waits. The generator has to tell the two apart (07).

[`leftovers`](https://github.com/eeeebbbbrrrr/aorta/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/runtime/leftovers) checked that nothing leaks, for 11 kinds of handle: buffer pin, page lock, relation, syscache tuple, table scan, active and registered snapshot, row type, file, SPI connection and LWLock. Each was held in a failing statement, in a subtransaction that failed, and outside one that failed, also after errors that leave another resource owner current or a page locked. A background worker with no transaction did the same, where the exit releases. There were no leak warnings.

**What still runs after an error:** all Blood code, `MemoryContextDelete` and `pfree`, and any release that no abort does. The last kind is few: kept SPI plans, session-level advisory locks, and wait event sets on 15 and 16.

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

Built, in [`runtime/aorta`](../../runtime/aorta/) (`error.blood`, `raise.blood`, `log.blood`).

```blood
fail aorta.Error.new(pgsys.ERRCODE_CHECK_VIOLATION, "a circle needs a radius")
fail aorta.Error { state: pgsys.ERRCODE_CHECK_VIOLATION, message: "a circle needs a radius", hint: "Write <(x,y),r>.", column: "area" }
```

`Error` is one plain struct with every field that Postgres has: message, detail, hint, context, the names of schema, table, column, type and constraint, query, positions and source location. Only `state` and `message` have no default. There is no separate `Report` and no `SqlState` type: a state is the `i32` that Postgres packs, so **every SQLSTATE has the name that it has in C**, `pgsys.ERRCODE_*`, and nobody writes a list of them.

| Operation | Needs | Meaning |
|---|---|---|
| `Error.new(state, message)` | nothing | The common case. |
| `e.sqlstate()` | nothing | `"22012"`, as users see it. |
| `aorta.sqlstate("MY001")` | nothing | The number for a state of your own. |
| `e.during(line)` | nothing | Adds a `CONTEXT` line. |
| `aorta.recover(e)?`, `aorta.discard(e)` | `pgsys.Raw` | See 5. |
| `aorta.notice(m)?`, `debug`, `info`, `warning` | `Log` | A message and nothing else. |
| `aorta.log(level, e)?` | `Log` | Every field, at a level from `.Debug5` to `.Warning`. |
| `aorta.logs(level)` | `Log` | Whether anybody would see it. |

A caught error is copied into Blood in full, table and constraint names included (RAN). So an `Error` stays valid after its `ErrorData` is gone, and no id or slot is needed.

`Error.new` needs no service, so a pure function can fail without gaining a `needs` row. Adding context reads like this:

```blood
let n = try { parse(row)? } catch { e => fail e.during("while reading row $i") }
```

This also works for an error that Postgres raised. Its line is added to the waiting error, and nothing else of that changes. Postgres collected its own lines when it raised the error, so ours come after those of all outer statements.

A closure form, `context(|| "...") { ... }`, is not available. Blood closures forward a generic `fails E` and cannot name a concrete failure type (RAN, `syntax_error`).

### 3.2 From Blood to Postgres

Glue ends every fallible body the same way:

```blood
        try { geo.places(a0)? } catch { e => { aorta.hand_over(e); 0 } }
```

The body needs no status to return: the waiting error is the status.

`hand_over` builds an `ErrorData` for an error that Blood made, and passes it to the ordinary wrapper of `ThrowErrorData`, which catches it at once. That detour adds the server's `CONTEXT` lines. Text from Blood is never a format string: a message, detail and hint containing `%s`, `%%`, `%m` and `%n` printed literally (RAN). An error from Postgres goes back unchanged: SQLSTATE, detail, hint, context and source location survive (RAN).

If there is no memory to build the error, that failure waits in its place.

**Soft errors.** When an input function was called with an `ErrorSaveContext` in `fcinfo->context` (16 and later) and no Postgres error waits, glue ends with `aorta.hand_over_softly(e, soft)` instead of `hand_over`, where C passes `soft` as `AORTA_SOFT()`. That notes the error where the caller looks for it, and returns NULL. An error that Postgres raised is never soft, because something was interrupted. Built and tested against that struct; `pg_input_is_valid` and `COPY ... ON_ERROR ignore` need glue for an input function.

### 3.3 Text encoding

Blood strings are UTF-8. Server messages are in the database encoding.

| Direction | Rule |
|---|---|
| Blood to server | `pg_any_to_server` from UTF-8. If it fails, non-ASCII bytes become `?` (RAN). An error about an error is worse than a lossy message. |
| Server to Blood | As it is, and U+FFFD for what is not UTF-8. A conversion may read catalogs, which is not safe right after an error. Only the copy in Blood is lossy: the error that waits keeps its bytes. |
| NUL inside a Blood string | Replaced with `\0` as two characters. C would truncate the message. |

### 3.4 Why the waiting error is state and not a type

The wish was that a Postgres error can be turned into a value only by name, so that other code can add to an error but not drop it. Blood's types do not give that today (RAN, `api`):

| Attempt | Result |
|---|---|
| A linear error in a `fails` row | Refused, `invalid_error_type`. |
| An ordinary error in a `fails` row | `catch { _ => {} }` drops it. Nothing marks that. |
| A linear error in `Result<T, PgError>` | Works with `?`, and dropping it is refused. But `catch` does not see it, every deferred release would have to consume one, and the whole API would have to leave `fails`. |

So the smallest state is **one pointer per call**.

### 3.5 FATAL and PANIC

`FATAL` runs `proc_exit` on top of the live Blood frames and never returns. Exit callbacks may re-enter Blood, which is safe because the stack below is intact. `defer` does not run. `aorta.log` has no `Fatal` level.

## 4. Traps

### 4.1 What happens

1. Blood records a code and a message of up to 1 KiB.
2. The runtime unwinds its own records first: held mutexes, box leases, arena scratch, interrupt mask. It does not run `defer` and does not free owned values.
3. It calls `blood_host_trap`, which calls `aorta_trapped`. That leaves an error, and C raises it (2.3).

```text
ERROR:  XX000: Blood trap: bounds_check: index 9 out of bounds for len 3
DETAIL:  in geo.nearest at src/geo.blood:142
HINT:  This is a bug in the extension, not in the query.
```

The raw message is `trap: bounds_check in rtp:rtp.state_add#fb57dc75... at src/rtp.blood:142: index 9 ...` (RAN). `aorta_trapped` removes every `#` followed by 64 hexadecimal digits, because a closure or a generic function is named by such a hash and it means nothing to a user (RAN, with the unstripped text as the control). Splitting the rest into the three lines above is not yet written. If it does not parse, the stripped text is used.

| Blood trap code | SQLSTATE |
|---|---|
| 7 `arena_out_of_memory`, 11 `heap_budget_exceeded`, 13 `host_memory_limit` | `53200` out_of_memory |
| all others (1 to 21 in `std/rt/mem.blood`) | `XX000` internal_error |

Integer overflow is deliberately not mapped to `22003`. A trap leaks and skips `defer`, so it must not look like a normal data error. Authors who expect overflow use checked arithmetic and fail with `aorta.NUMERIC_OUT_OF_RANGE`.

### 4.2 Traps that are not contained

| Case | Result | Defense |
|---|---|---|
| Trap in a closure passed to C | exit 101, and the postmaster restarts every session | D7: never pass one. `aorta check` rejects a closure argument to any `extern service`. |
| Trap while unwinding another trap | exit 101 (VERIFIED, `__blood_export_unwind_marked` clears the boundary first) | None. Unwinding runs only runtime code. |
| A trap flagged `TRAP_FLAG_FATAL` | exit 101 (VERIFIED) | None. The runtime's own invariants are broken. |
| Stack overflow | `SIGSEGV` | Section 7.2. |

### 4.3 What a trap leaves behind

- **Owned Blood values** in every frame that was skipped. They leak. Nothing marks which blocks belong to which frame, and Blood has no allocator parameter on `Vec` or `str`, so nothing can free them.
- **Whatever a skipped `defer` would have ended.** What an abort releases is released by the `ERROR` that follows. The rest stays, as after an error in C that nobody cleaned up.

**The case to document is a subtransaction:**

> A trap inside a subtransaction that you began leaves it open, as an error raised there by C code would: inside `BEGIN` the end of the transaction repairs that, and outside it the session must be closed.

This is what happens, on every major, and it is the same for a C function that calls `BeginInternalSubTransaction` and then `ereport` (RAN, [`subtransactions`](https://github.com/eeeebbbbrrrr/aorta/tree/0493fb3abe7b674d8828195c834abd7abfedaf26/probes/runtime/subtransactions)):

| Where the function was called | Afterwards |
|---|---|
| A statement outside a transaction block | The next statement is refused with `25P02`. `ROLLBACK` is `FATAL` and ends the session. |
| Inside `BEGIN` | `ROLLBACK` cleans up, and so does `ROLLBACK TO` a savepoint. |
| Under an `EXCEPTION` block of PL/pgSQL | PL/pgSQL rolls back ours in place of its own, and reports the error as caught. A server with assertions stops. Another goes on inside the open subtransaction: in a `BEGIN` block, `COMMIT` still works, but **outside one the session loses everything it writes from then on, without a message**, until a `ROLLBACK` ends it as above. |

## 5. Going on after an error

### 5.1 `recover` and `discard`

```blood
for row in rows {
    try { load(row)? } catch { e => { aorta.recover(e)?
        skipped = skipped + 1 } }
}
```

| | The waiting error | If it is a cancel |
|---|---|---|
| `recover(move e) fails { Error }` | is dropped | it stays, and comes back as the failure. The `?` ends the loop |
| `discard(move e)` | is dropped | is dropped too. For the top of a worker's loop, after its transaction was aborted |
| neither: `catch { _ => .. }` | is raised when Blood returns | the same |

This is all that error handling itself needs. It says only that the author has dealt with the error, like `FlushErrorState` in C. **Undoing what the failed code did is the author's part**: `recover` without a rollback is allowed, and right only for calls that promise a clean failure. C has the same rule.

### 5.2 A cancel is not swallowed (R17)

A loop that skips bad rows must not skip Ctrl-C or `statement_timeout`, and Postgres has already cleared its flag when it raises the cancel. That is why `recover` treats `57014` differently from other errors. It is the only SQLSTATE the runtime knows.

- Nine kinds of loop ended 1 to 3 ms after the timeout (RAN, [`cancel`](https://github.com/eeeebbbbrrrr/aorta/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/runtime/cancel); [`cancels.blood`](../../runtime/tests/src/cancels.blood) keeps the loops that differ).
- **A loop that drops every error with `_`** runs to its own end, and then the cancel is raised. That is the programmer's decision. It can still be terminated if it checks for interrupts.

### 5.3 Rolling back

Subtransactions are bindings like any others. One function begins something and two end it, so the generator gives the first a linear result:

```blood
fn BeginInternalSubTransaction(name: Option<CString>) -> Subtransaction fails { Error }      // linear
fn ReleaseCurrentSubTransaction(move s: Subtransaction) fails { Error }
fn RollbackAndReleaseCurrentSubTransaction(move s: Subtransaction) fails { Error }
```

Leaving one open, ending it only when nothing fails, and ending it twice do not compile (RAN: `linear_not_consumed`, `use_after_move`). An author writes the pattern once, as PL/pgSQL does in `exec_stmt_block`:

```blood
let s = BeginInternalSubTransaction(.None)?
let r = {
    errdefer { try { RollbackAndReleaseCurrentSubTransaction(move s)? } catch { _ => {} } }
    body()?
}
ReleaseCurrentSubTransaction(move s)?
```

- The caller puts back `CurrentMemoryContext` and `CurrentResourceOwner` afterwards. Postgres leaves its own.
- The inner block matters. An `errdefer` that also covers the release is refused, because the release has consumed `s`.
- **If the release itself fails, nothing is left to roll back with.** PL/pgSQL rolls back in that case. A failure that hands `s` back would allow it; that is open for the generator.

## 6. Memory contexts

### 6.1 API

Built, in `runtime/aorta/memory.blood`. A function that wants a context takes it as a parameter, which is no SQL argument:

```blood
@pg.fn
pub fn joined(cx: aorta.Context, a: str, b: str) -> aorta.Text from { cx } needs { aorta.Mem } fails { aorta.Error } { cx.text("$a$b")? }
```

`Context` is the context that was current when Postgres called. There are only views of one. `Child` is a context of the author's own; it is `linear`, so forgetting it does not compile.

| Operation | Notes |
|---|---|
| `cx.text(s)?`, `cx.bytes(b)?`, `cx.name(s)?` | One copy. The result borrows from `cx`. |
| `cx.scratch() { c => ... }?` | A child for the length of a block. What is made there cannot leave it. |
| `cx.child()? -> Child` | Then `defer c.delete()`. |
| `c.cx() -> view Context` | To make things in the child. |
| `c.reset()`, `c.delete()` | Refused while a value from `c` is in use. |
| `c.keep(longer) -> view Context` | Puts the child under a context that lasts longer, with all that is in it. |
| `cx.enter() { ... }?` | Makes `cx` current for raw calls. The block cannot give back a `view str`. |
| `cx.used() -> u64` | `MemoryContextMemAllocated`, for tests and limits. |
| `cx.raw()` | The C pointer. Needs `std.Unsafe`. |

**A value is fetched into the context that it is lent from,** not into the current one. `t.as_str()?` inside `enter` would otherwise lend memory of a shorter life under the name of a longer one. The first version did (RAN: the test fails without the switch).

Every child is an `AllocSet` with a small first block. Other kinds, and labels, are calls of `pgsys` until somebody needs more.

**Two things about `linear` that authors meet.** Blood refuses `assert` while a `Child` waits for its `defer`: assert after the block, or use `scratch`. And with `errdefer c.delete()`, nothing after `c.keep(..)` in the same block may fail; put the fallible part in a block of its own.

**`mut` on a parameter does not by itself end borrows.** Blood reads the callee's body, across packages: if the body never writes the parameter, views taken earlier still compile after the call. A service operation always counts as a write. So a method that invalidates memory must hand its `mut` parameter to a service operation, or write one of its fields. P10 shows it: `fn Context.reset(mut cx) { Mem.reset(mut cx) }` ends every borrow, and the same method written as `Mem.reset_at(cx.p)` lets a `Text` be read after the reset. `move` has no such gap: a borrowed value cannot be moved, whatever the body does. In this document the rule applies to `reset` and to every shim that takes the handle's address. `delete` and `keep_in` take `move`.

### 6.2 Per-row scratch

```blood
let scratch = cx.child()?
defer scratch.delete()
for row in rows {
    let label = scratch.cx().text(row)?
    out.push(label.as_str()?.len())
    scratch.reset()
}
```

RAN: a hundred rows of 100 kB never hold more than one. Keeping `label` past the reset is a `live_view` error (architecture A7, RAN).

### 6.3 Moving data

| From | To | How | Copies |
|---|---|---|---|
| Blood `str`, `Vec<u8>` | context | `cx.text(s)`, `cx.bytes(b)` | 1 |
| Blood builder | context | build in place (03) | 0 |
| Postgres bytes | Blood view | `t.as_str()`, `t.as_bytes()` | 0 |
| Postgres bytes | Blood owner | `.to_owned()`, `.to_vec()` | 1 |
| context | another context | `t.copy_to(cx2)` | 1 |
| context | a longer one | `c.keep(longer)`, which is `MemoryContextSetParent` | 0 |
| Blood owner | context-managed | `Held<T>`, section 6.4 | 0: what it owns stays on Blood's heap |

**A Blood-owned buffer can never become a palloc chunk.** `pfree` and `repalloc` read a chunk header that `malloc` memory does not have. Handing Blood's buffer to Postgres as a `Datum` is therefore never offered, even where it would appear to work.

### 6.4 Blood state that outlives a call

Built, in `runtime/aorta/held.blood`. A compiled regex, a parsed model, a scan's position or an aggregate's map must survive between calls.

```blood
pub struct Model { weights: Vec<f64>, names: Vec<str> }

@pg.fn
pub fn score(mut model: aorta.Cache<Model>, x: f64) -> f64 fails { aorta.Error } { model.get() { load_model()? }?.predict(x) }
```

**The author sees a `mut` parameter.** It is no SQL argument. Glue takes the value out before the call and puts it back afterwards, so the author needs no service and no annotation on the type, and Blood's ordinary rules cover the rest. An accessor such as `site.state<Model>()` cannot be offered to safe code: a service has no generic operations, and moving a value by its bytes needs `std.Unsafe` (RAN, `syntax_error`).

| Author writes | Lives as long as | Typical use |
|---|---|---|
| `mut c: aorta.Cache<T>` | the query's own memory of this call site (`fn_extra`, `fn_mcxt`) | something compiled or loaded once per query |
| `mut s: aorta.Session<T>` | the session; every function that names the same `T` shares it | caches for the backend |
| the state of an aggregate, a set or a callback table | the context that glue parks it in | 03 section 11, 05 |

`value` is an `Option<T>`; `get` fills it. If the function fails, what it changed stays.

**For glue**, all with `pgsys.Raw`:

| Operation | Notes |
|---|---|
| `Held.park(cx, kind, dropper, .Some(x))? -> Held<T>` | Parks a value in any memory context. |
| `cached<T>(flinfo, kind, dropper)?`, `in_session<T>(kind, dropper)?` | Find the block of a `Cache` or `Session`, or add an empty one. |
| `h.take() -> Option<T>`, `h.put(option)` | Around the call. `put` runs on failure too. |
| `h.address()`, `Held.at<T>(p)` | A block is one address, such as an aggregate's `internal`. Who has one must know its `T`. |
| `kind_at(p)`, `Held.at<T>(p).drop()` | For the dropper. |
| `lost()` | The error for a state that a trap has taken, where a new one would give a wrong answer. |

- **Dropping needs the concrete type**, and Blood can neither export a generic function nor store the address of one (RAN). So glue numbers the types that a library parks, and writes one callback per library: `match aorta.kind_at(p) { 0 => aorta.Held.at<Model>(p).drop(), .. }`. The address of its C entry point is the `dropper`. The number of the type is also what `cached` looks for.
- The block is in palloc memory: a `MemoryContextCallback`, the number, and the bytes of an `Option<T>`. There is no limit on how many. A `std.hot` box was rejected because it has 65,536 slots per process.
- **After a trap** between `take` and `put` the block is empty and the value leaks. The callback finds nothing, so nothing is freed twice (RAN).
- **The state borrows nothing.** `std.Storable` excludes views, so a `Text` cannot be kept by accident. Keep its `str`.
- Dropping runs only code that the compiler makes, so it cannot call Postgres.
- It relies on moving a value by copying its bytes, which Blood does not document. `std.hot` does the same, and the tests here would show a change.
- `FuncCallContext` uses `fn_extra` too. A set-returning function that has a `Cache` must keep its rows' state in one `Held`, and not call `init_MultiFuncCall`.

### 6.5 When Postgres aborts

| Memory | On `ERROR` |
|---|---|
| Blood values in live frames | Freed normally. The error arrives as a value and Blood unwinds itself. |
| `Held`, `Bound` | Freed by the callback when the context is deleted during cleanup. |
| palloc memory | Freed by its context. |
| Anything when Blood trapped | Blood owners leak (section 4.3). Contexts are still cleaned up. |

No Aorta code needs a transaction callback to clean up Blood memory. Architecture P1 measured no growth in backend memory over 300,000 caught errors. P5 adds that no contexts are left behind.

## 7. Interrupts, stack and signals

### 7.1 Interrupts

`CHECK_FOR_INTERRUPTS()?` is a generated binding, and so are `HOLD_INTERRUPTS` and `RESUME_INTERRUPTS`. Aorta adds nothing by hand.

- In a tight loop, test `INTERRUPTS_PENDING_CONDITION()` first. It cannot raise, so it costs one plain C call, about 1 ns (section 11).
- Cancellation can also arrive in any guarded call that checks for it. It is an ordinary error, and it stays waiting (5.2).
- A loop that never checks cannot be canceled, as in C.
- **Do not read `InterruptPending` through `Ptr.read`.** It is `volatile` in C. Blood emits an ordinary load, which LLVM may move out of the loop. Bindgen (01) emits a C accessor for every `volatile` global.

An `ERROR` inside a critical section is a `PANIC`. So is a trap: `hand_over` passes it to `ThrowErrorData`, whose `errstart` promotes it (VERIFIED by reading, not run).

### 7.2 Stack depth

Recursive Blood code calls `check_stack_depth()?`, a generated binding, at each level. It then gets `54001` instead of a crash (RAN). Recursion through SQL is caught by Postgres's own checks (RAN), so entry points make none.

**This is not complete.** Blood allows a single stack frame of up to 16 MiB (VERIFIED, `MAX_STACK_FRAME_BYTES`), while Postgres keeps a margin of 512 KiB below the limit (VERIFIED, `STACK_DEPTH_SLOP`). A function with a large local array can jump past the guard. Nothing warns about it yet (RUNTIME-W8). The full fix is U5 upstream.

### 7.3 Signals

- A library build installs no signal handlers. Its undefined symbols include `sigprocmask` and `raise` but not `sigaction` or `sigaltstack` (RAN, `nm` on the archive).
- Postgres handlers are C and only set flags, so they may interrupt Blood code at any point.
- A Blood function is never installed as a handler.

## 8. Callbacks and hooks

Every entry from C has a generated entry point. Two kinds:

| Entry | On an error or trap | Services |
|---|---|---|
| What Postgres lets raise: SQL functions, most hooks, `_PG_init`, worker mains | raise it | all that are legal there |
| What it forbids to raise: context reset callbacks, and the callbacks that 07 infers | never raise | `CallbackSafe` |

07 says which is which, from Postgres's own code. `pub bundle CallbackSafe = { Log }`: a callback that calls a binding which runs SQL does not compile, because nothing provides it (RAN).

The second kind uses `AORTA_CALLBACK`. In place of `aorta_raise` it calls a Blood export that writes the error or trap at `WARNING` through an ordinary wrapper. RAN (P15), for a context callback that traps and one that fails, during a successful statement and during an abort, and for one that traps again while its trap is reported.

**It puts the two interrupt counts back.** This is the one value that C restores. Raising an error sets both counts to 0, even if it is caught at once, and `AbortTransaction` calls such callbacks while it holds interrupts. Without the restore its own `RESUME_INTERRUPTS` fails an assertion (RAN, found by this probe). A trap skips every `defer`, so Blood cannot do it.

The reason for the split: an `ERROR` raised after the commit record is written becomes `PANIC`, "cannot abort transaction %u, it was already committed" (VERIFIED, `RecordTransactionAbort`).

### 8.1 While an error is in flight

**`finally` hooks need no C.** The rest of the hook chain is called through a wrapper, so its error reaches Blood as a value and waits. The body then runs with `CallbackSafe` only. An error of its own does not replace the first (2.4). Running such a body inside `PG_FINALLY` would lose the original error, because `aorta_catch` empties the error stack (V1). RAN (F1, [`hooks`](https://github.com/eeeebbbbrrrr/aorta/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/runtime/hooks)).

**`emit_log_hook`** runs inside `EmitErrorReport` with the message still on the stack, so nothing may be flushed there, and it may be called with no memory left. The body gets no Postgres service at all: it is pure Blood over a borrowed `LogEvent` and writes to a fixed buffer. No guarded wrapper is reachable, so `FlushErrorState` cannot run. Its entry point, `AORTA_LOG`, touches nothing of Postgres's. A trap in it jumps back there and is not reported. The rest of the chain is called after Blood has returned, because a later hook may raise. RAN (P20). A hook that calls Postgres through a guard loses messages or crashes the backend (RAN, as the control).

### 8.2 Re-entry

Nested entries form a stack of `AortaCall`s through `outer`. Each is popped before anything is raised, so no jump leaves a dead one behind. Hooks and their chains are generated (07 section 5.4). An error from further down a chain arrives in Blood as a value, because the chain is called through a wrapper.

## 9. `_PG_init`

```c
void _PG_init(void) { AORTA_ENTER(pg_init(), aorta_raise); }
```

The body is generated Blood. It runs the author's `@pg.init` function and installs hooks, through wrappers.

- **It can run twice.** `internal_load_library` calls `_PG_init` before adding the library to its list, and does not call `dlclose` when it throws (VERIFIED, `dfmgr.c`). The next use runs it again with the same static variables. The hooks come after everything that can fail, so they are never installed twice. The author's function does run again from its start: a setting that it defined the first time is defined already, and Postgres refuses it. Define settings last, or start a new session.
- **Hooks go last**, so a failed init leaves none behind.
- In the postmaster there is no outer handler, so a rethrown error becomes `FATAL` and the server does not start. That is correct for `shared_preload_libraries`.

## 10. Processes, threads and libraries

### 10.1 Fork

P1 preloaded the library, allocated, created a `std.hot` box, trapped and recovered in the postmaster, then used the same box from a backend. It worked on all five majors (RAN, macOS). This answers architecture probe A14 for macOS.

Why it should hold on Linux (VERIFIED by reading; `fork` RAN there too):

- Blood identifies a thread by the address of a thread-local variable, not by `gettid`. That address is the same in the child, so boxes made in the postmaster stay owned.
- Library mode uses the general thread-local model, not `initial-exec` (`rt_tls_model`), so `dlopen` needs no reserved space.
- The runtime registers `pthread_atfork` only when lock debugging is on.

Two rules follow. Blood code in the postmaster must not start threads, and it must not draw random seeds that children would then share. Blood's maps use a fixed hash with no seed, so they are unaffected. Hostile keys can make them slow: use `std.SecureMap` for keys that come from users.

**Environment variables.** The runtime reads `BLOOD_RT_GUARD`, `BLOOD_RT_SCRUB`, `BLOOD_RT_NOCACHE`, `BLOOD_THREADS` and others from the server's environment on first use. They change behavior and speed. The test runner (06) uses `BLOOD_RT_SCRUB=1` deliberately. Production packaging notes tell operators not to set them.

### 10.2 Threads

A backend is single-threaded. `elog` and `palloc` assume it.

- `caps: []` keeps the author from holding `.Scheduler`, so `std.tasks` is unavailable. A root that provides `PoolTasks` under `caps: []` is refused with `service_wiring` (RAN, P11).
- No service of `aorta` or `pgsys` is declared `shareable`, and Blood lets workers reach only `shareable` services. So only pure code could run on a worker.
- Threads started by a third-party C library must block all signals. Otherwise a Postgres handler runs on them.

### 10.3 Several Aorta extensions in one backend

Each library links its own copy of the runtime and of `aorta.c`, with its own `aorta_call`. The export list hides all of it. [A test](../../tool/testing/live/src/together_tests.blood) runs two in one session: values, errors and traps four calls deep through both, a planner hook in each, in both orders of loading. It does so again with one of them made by an aorta whose `AortaCall` has another layout.

- **`--rt-prefix` is not needed.** It renames five host functions (VERIFIED, `cdylib_host_hooks_for`). The export list hides those and about 100 more. Using both would only mean a different `aorta.c` per extension.
- **State cannot be confused.** A `Held` block carries the kind number of the library that made it and is reached only through that library's statics or callbacks.
- **Settings.** Aorta defines none of its own in the first release, so two libraries cannot collide. An extension that ships versioned libraries can collide with itself; so such a library refuses to load where another version is loaded (04 section 9, V6).
- **Cost.** Each library carries its own runtime. 06 measures the size.
- **On Linux**, a leaked symbol would bind across libraries because Postgres loads with `RTLD_GLOBAL` (VERIFIED, `dfmgr.c`). The final link must use a version script and `-Bsymbolic`. The export audit in architecture section 10 is what proves it.

### 10.4 Parallel workers

- A worker loads the library and runs `_PG_init` again unless it was preloaded. Blood state in the leader does not exist in the worker. A function with a per-session cache may still be `parallel_safe`: each worker has its own.
- Errors and traps in a worker reach the leader with SQLSTATE, Blood file and line, and `CONTEXT: parallel worker` (RAN on 18.6 with `debug_parallel_query`).
- **The worker may load a different build.** The leader keeps the library it mapped, and a worker opens the file as it is now. After a file was replaced, leader and worker ran different versions in one query (V7). So the state of an aggregate starts with a number for its fields, and a mismatch is an error: "a parallel worker has another version of this extension: run the query again". The same test replaces a library under a session, which keeps the old one.
- Blood values never go into shared memory: they hold process-local pointers. Only `Copy` `@repr(C)` types may.

## 11. Performance

P9 ([`cost`](https://github.com/eeeebbbbrrrr/aorta/tree/0493fb3abe7b674d8828195c834abd7abfedaf26/probes/runtime/cost)), release build, best of five runs of 20 million calls. The Mac is a laptop with assertion-enabled servers, the Linux machine an x86-64 server without. Both cover five majors, and both were shared. RUNTIME-W14 measures properly.

| Path, ns per call | C frames, before (macOS, 18.6) | macOS | Linux |
|---|---|---|---|
| Entry point of a body that calls nothing outside Blood, over a bare C function | 4.7 | 1.0 to 1.5 | 1.7 to 2.7 |
| Same with a bounds check, so it can trap | 8.5 | 1.9 to 2.0 | 3.1 to 4.0 |
| **Entry point of a body that can call Postgres, or uses a raw pointer** | not measured | 3.0 to 3.3 | 5.1 to 5.8 |
| One guarded call | 5.8 | 4.6 to 5.7 | 6.5 to 6.9 |
| One release: the test for a waiting error, and a guarded call | | 4.7 to 5.3 | 8.1 to 9.7 |
| One nothrow call | 1.0 | 1.1 | 1.5 |
| One interrupt check with nothing pending | 1.0 | 0.8 | 1.2 to 1.4 |

A hook that only calls the rest of its chain adds about 7 ns on macOS (18.6 and 19rc1). The same hook in C adds about 0.1, or 4 with a `PG_TRY` ([`callbacks`](https://github.com/eeeebbbbrrrr/aorta/tree/598b238597a49131d28935ab705170858d65c6af/probes/bindings/callbacks), assertion-enabled servers). It is the third row and one guarded call.

**The third row is what real functions pay.** The first two are for bodies that provably call nothing outside Blood (VERIFIED, `export_is_pure_leaf`).

**Against C and pgrx.** x86-64 Linux, Postgres 18.7 without assertions, one pinned core of a shared machine, through fmgr. Each number is the lower quartile of 31 sessions, with the four versions taking turns. The first three columns are [`cost`](https://github.com/eeeebbbbrrrr/aorta/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/cost); pgrx is a port of the same functions.

| ns per call | C | Blood 0.0.19 | pinned Blood, `--host-trap` | pgrx 0.20.1 |
|---|---|---|---|---|
| Return an argument | 1.7 | 7.9 | 3.3 | 6.7 |
| Add with an overflow check | 1.7 | 16.3 | 4.5 | 6.8 |
| Could call Postgres, does not | 2.2 | 23.4 | **7.3** | **6.6** |
| One guarded call | 7.1 | 29.2 | 13.5 | 15.1 |
| 10 guarded calls | 58.7 | 91.3 | 72.7 | 102.2 |
| 100 guarded calls | 549.5 | 645.4 | 627.7 | 912.5 |
| Own a value, `defer`, one guarded call | 11.0 | 49.8 | 19.7 | 24.5 |
| `get_typlen`, guarded | 25.3 | 53.9 | 33.1 | 36.1 |
| Count a letter in a text | 16.0 | 43.4 | 25.6 | 27.3 |

| ns per row of `count(f(x))` over a million rows | C | Blood 0.0.19 | pinned Blood | pgrx 0.20.1 |
|---|---|---|---|---|
| Return an argument | 139.7 | 149.3 | 141.7 | 147.2 |
| Add with an overflow check | 139.5 | 159.8 | 142.2 | 146.0 |
| Own a value, `defer`, one guarded call | 161.8 | 205.2 | 164.9 | 170.3 |
| `get_typlen`, guarded | 170.5 | 201.5 | 175.6 | 180.7 |
| Count a letter in a text | 154.4 | 190.9 | 166.8 | 178.2 |

**The goal of costing no more than pgrx is met, except in one row.** A function that could call Postgres and does not pays 0.7 ns more. A second run put the pinned Blood and pgrx in the same order in every row. Between the runs, the pinned Blood's times per call moved by up to 0.6 ns (1.2 for 100 calls) and its times per row by up to 4. So the 0.7 ns, seen in both runs with quartiles that do not overlap, is small but real. Per row, the first two rows do not tell the pinned Blood from C.

**Through `@pg.fn`, with the conversions of 03.** C, Aorta and pgrx 0.20.1 on one server and one pinned core, x86-64 Linux, Postgres 18.7, a UTF-8 database, lower quartile of 15 sessions. The loop that times calls is another one than above and adds about 1.8 ns to each.

| Function | ns per call: C | Aorta | pgrx | ns per row: C | Aorta | pgrx |
|---|---|---|---|---|---|---|
| Return an `int4` | 3.5 | 5.2 | 8.5 | 143 | 144 | 150 |
| Return an `int8` | 3.5 | 5.2 | 8.4 | 142 | 144 | 148 |
| `Option<i32>`, beside an argument that must not be NULL | 3.6 | **10.5** | **8.5** | 143 | 150 | 149 |
| Count a letter in a `str` | 9.6 | 22.5 | 29.1 | 150 | 168 | 177 |
| The same through `Text` and `as_str()?` | 9.6 | 32.4 | | 150 | 180 | |
| Return a `str` argument, one copy | 10.5 | 35.4 | 38.4 | 167 | 188 | 185 |
| Return a text that Blood owns | | 40.3 | 49.6 | | 206 | 200 |
| Sum `[f64]`, four elements | 10.0 | 13.1 | 76.7 | 158 | 160 | 226 |

Per call, Aorta costs less than pgrx in every row but one. Per row, returning a text costs about the same: a second run gave 191 and 189 ns for the argument, and 196 and 203 for the owned text. The other rows repeated within 3 percent, `Option<i32>` within 5.

**The row that costs more is Blood's.** A body that can fail gets an export frame which saves and restores Blood's arena base, its watermark, the call depth and the jump target. A body that cannot fail has none. That is the 5 ns between the first row and the third, and the same finding as in the table before.

**What profiling removed.** Blood returns a view through memory as two halves, and the caller reads it as one 16-byte value. The processor cannot forward that and waits: 17 percent of returning a text. So the short path of `text_in` and `text_out` is inline. In a `SQL_ASCII` database each text is scanned as well, because its bytes may be anything: returning one then costs 62 ns, and pgrx 38.

**A text that Blood only lends** (`-> view str`, `-> Option<view str>`) is not copied by Blood. It lies in an argument or a memory context, so it is still there when Blood has returned: Blood leaves its address and length in `aorta_slot`, returns 1, and the C entry makes the `text` of them (`AORTA_TEXT`). A `[u8]` goes the same way. No frame of Blood is left then, so an error of `palloc` can go its way without a guard. That saves 9 ns. If a parameter's value may lie in Blood's memory (a `mut` one, or a list of texts), Blood makes the copy as before.

Generating the bindings costs a build about 6 s for this umbrella of 22 headers: generator 2, bindgen 1, compiling the wrappers 2 to 3. For all headers, compiling takes 4 to 6 s. The result can be cached per server.

A guard costs four to five times a plain call. So:

1. **Prefer the Postgres function that does the whole job.** `heap_deform_tuple` reads ten columns under one guard.
2. **Keep the nothrow list short.** It pays off only for functions called per value: context switches, varlena headers, `DatumGet*`.
3. **Prefer Blood field reads to accessors.** They cost no call at all.
4. `PG_TRY` uses `sigsetjmp(buf, 0)`, so there is no system call (VERIFIED, `elog.h`).

## 12. Known holes

| # | Hole | What the design does |
|---|---|---|
| H1 | A trap leaks Blood memory and skips `defer` | `ERROR` cleans up what an abort releases. The rest is documented (4.3). |
| H2 | A `defer` that restored something outside Postgres's knowledge (a C library's lock, a temporary file) is skipped by a trap | Documented. Bind such things to a context with `cx.bind`. |
| H3 | A trap in a closure passed to C kills the backend | Documented: use a layer (07 section 5.4). Upstream U3. |
| H4 | A large single frame can skip the stack guard | Not caught. Upstream U5. |
| H5 | Recursion without a stack check crashes | Documented: call `check_stack_depth`. Upstream U5. |
| H6 | A function wrongly listed as nothrow jumps over Blood | The default is guarded, and the list is 12 names (01 section 7.2). |
| H7 | Code with `std.Unsafe` can call a Postgres function by address, through a `CFn`, without a guard | Not caught. Hooks have `h.prev()`, and SQL functions `cx.function`, so nothing in an extension needs it. |
| H8 | An author's own C source can throw through Blood | Include `aorta.h` and use `AORTA_WRAP`. Documented, not enforced. |
| H9 | Raw pointers can outlive their context | Inherent in R4. `CLOBBER_FREED_MEMORY` in assert builds finds many. |
| H10 | Blood's ownership checker is documented as incomplete | The rejection suite pins what we rely on. |
| H11 | An unrelated call can free memory behind a view | Every such API takes its lender by `move`, or by `mut` and passes it on as `mut` to a service operation (6.1, 03, 05). `mut` alone is not enough. |
| H12 | Changing a catalog, GUC or static variable and then trapping leaves it changed | Use the server's transactional mechanisms (`NewGUCNestLevel`), never `defer` alone. |
| H13 | An error swallowed in a no-throw callback may hide damage | Reported at `WARNING`. The alternative is `PANIC`. |
| H14 | `FATAL` skips every `defer` | Inherent. Nothing outside the process may depend on `defer`. |
| H15 | `setjmp` in a wrapper with values held in registers | Wrappers keep nothing across the jump. Reviewed once, in the generator. |
| H16 | `catch { _ => {} }` in a loop delays a cancel until the loop ends | Documented (5.2). |
| H17 | Code that goes on after a caught error, or after `recover` without a rollback, runs on whatever the failure left | As in C (5.1). |

## 13. Probes

The programs are gone. What they checked about our own code is in [`runtime/tests`](../../runtime/tests/), run by `aorta test`; the links go to the last commit that had the rest. Each had controls that turned one rule off and showed the failure it prevents. The kept tests were tried the same way: seven rules of the runtime were broken, one at a time, and the tests caught each (RAN, macOS).

Done, on five majors, macOS arm64 with assertions and Linux x86-64 without, with the pinned Blood:

| ID | Question | Result, and program |
|---|---|---|
| RUNTIME-P1 | Does the runtime survive preload and `fork`, including a trap in the postmaster? | RAN: yes, and in 20 backends at once. [`fork`](https://github.com/eeeebbbbrrrr/aorta/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/runtime/fork), now in [`runtime/tests`](../../runtime/tests/) |
| RUNTIME-P2 | What happens if saving an error fails? | RAN: contained with the nested guard. Control: without it, `defer` is skipped and the SQLSTATE is lost. [`errors`](https://github.com/eeeebbbbrrrr/aorta/tree/7059b96316ba5693135105c230ae15ccf6b9c20c/probes/runtime/errors), now in [`runtime/tests`](../../runtime/tests/) |
| RUNTIME-P3 | Do nested subtransactions through bindings alone keep data, owner and context right? | RAN: yes. Three ways to leave one open or end it twice do not compile. `subtransactions` |
| RUNTIME-P4 | What does a trap in an open subtransaction leave? | RAN: the same as an `ereport` there in C (4.3). `subtransactions` |
| RUNTIME-P5 | Do recovered errors leak? | RAN: no stray contexts, in one call or in many. [`runtime/tests`](../../runtime/tests/) |
| RUNTIME-P6 | Do Blood-raised detail and hint survive, with no format injection? | RAN: yes. [`runtime/tests`](../../runtime/tests/) |
| RUNTIME-P7 | Can Blood state live across calls and be freed by a context? | RAN: yes, also after an error or a cancel. A trap inside strands the box. [`state`](https://github.com/eeeebbbbrrrr/aorta/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/runtime/state) |
| RUNTIME-P8 | Can `malloc` be interposed at the final link? | RAN: yes. Slab blocks bypass it through `mmap`. `malloc` |
| RUNTIME-P9 | Cancel, stack limit, impossible allocation, call costs | RAN: `57014`, `54001`, `53200`; costs in section 11. Controls: unchecked recursion, and a 4 MiB local under `max_stack_depth = 7MB` (H4), kill the backend. [`cancel`](https://github.com/eeeebbbbrrrr/aorta/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/runtime/cancel), `stack`, [`traps`](https://github.com/eeeebbbbrrrr/aorta/tree/7059b96316ba5693135105c230ae15ccf6b9c20c/probes/runtime/traps), `cost` |
| RUNTIME-P10 | Do the API shapes type-check, and is misuse refused? | RAN without a server: yes, with the expected codes, also for 3.4 and 5.1. Control: a `reset` that hands on only the address is accepted (6.1). [`api`](https://github.com/eeeebbbbrrrr/aorta/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/runtime/api) |
| RUNTIME-P11 | Does `caps: []` block the thread pool? | RAN (checked): yes. With the cap, the same program compiles. `library` |
| RUNTIME-P15 | Is a no-throw callback safe during abort, including a trap in it? | RAN: yes, a `WARNING` each. It found that the interrupt counts must be put back (8). [`runtime/tests`](../../runtime/tests/) |
| RUNTIME-P16 | Does `COMMIT` in a procedure leave the call usable? | RAN: a trap after it gives the trap's error and a working session. `subtransactions` |
| RUNTIME-P20 | Can a Blood body serve `emit_log_hook` safely? | RAN: yes, with a trap in it as well, also while another trap is reported. Control: a guarded call in the hook loses messages or crashes. [`runtime/tests`](../../runtime/tests/) |
| F1, F10 | Does the first error survive a cleanup that fails, and a nesting counter an error? | RAN: yes, with a `defer` around the call of the chain. [`hooks`](https://github.com/eeeebbbbrrrr/aorta/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/runtime/hooks) |
| RUNTIME-P21 | If releases do nothing after an error, does the abort release everything? | RAN: yes, 11 kinds of handle in three situations, and in a worker without a transaction. Controls: calling through crashes, or loses a page on 19. [`leftovers`](https://github.com/eeeebbbbrrrr/aorta/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/runtime/leftovers) |
| R17 | Does a cancel end loops that recover from errors? | RAN: within 3 ms on macOS, unless `_` drops it. [`cancel`](https://github.com/eeeebbbbrrrr/aorta/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/runtime/cancel), now in [`runtime/tests`](../../runtime/tests/) |
| AR-12 | Is any error lost, invented, or hidden from a cancel, in any state? | RAN: no, in all states of the model, and the real code agrees with it at every step of two nested calls, callbacks and the log hook included. [`runtime/tests`](../../runtime/tests/) |

Open:

| ID | Question | Smallest program | Expected | Fallback |
|---|---|---|---|---|
| RUNTIME-P12 | Do they hold on Linux arm64? **Yes** (RAN, `runtime/tests`) | The same suite | same results | none needed so far |
| RUNTIME-P13 | Can `CallSite.state<T>` be generic over `Held` with a fallible closure? | The section 6.4 example | compiles, runs | glue generates one accessor per `@pg.state` type |
| RUNTIME-P14 | Does `errsave` through a wrapper work with `pg_input_is_valid` and `COPY ... ON_ERROR ignore`? | A type whose `parse` fails | soft failure on 16 and later | errors stay hard; documented |
| RUNTIME-P17 | Does a failed `_PG_init` recover on the next load? | Fail once, then succeed | one set of GUCs and hooks | refuse to load again in that backend |
| RUNTIME-P18 | Does LLVM hoist a Blood load of `InterruptPending`? | A loop that reads it; inspect the code | yes, which confirms the rule in 7.1 | the rule stays either way |
| RUNTIME-P19 | Does `Held` state made in the postmaster work after `fork`? | Park in a preloaded `_PG_init`; use and drop in two backends | independent, correct | build it in each backend on first use |
| RUNTIME-P22 | Does a kept value (6.6) survive from call to call, and go with its owner? | A set-returning function and an aggregate that keep the largest `text`, 100,000 rows, with a failure half way | right answer, no growth | a Blood copy |

## 14. Work items

| ID | Work | Depends on | Accepted when |
|---|---|---|---|
| RUNTIME-W1 | Clean up P1 to P11 and move them to `probes/runtime/` with negative controls | AR-1 | **done**; the probes have since become [`runtime/tests`](../../runtime/tests/) or were deleted (13) |
| RUNTIME-W2 | `aorta.h`, `aorta.c`: wrap, enter, catch, raise. In the generator's prototype already | W1 | **done**: [`crossing`](../../runtime/tests/src/crossing.blood) is the state machine, and `replay` has the real code take each step, on five majors |
| RUNTIME-W3 | `aorta_trapped` in Blood: message parser and SQLSTATE map | W2 | **done**: every trap is an `XX000` with Blood's own text, file and line, so there is no map. Tests: a bounds check, a failed assert, a trap in a `defer`, and one while a trap is reported |
| RUNTIME-W4 | `Error`, `hand_over`, `recover`, `discard`, `Log`, encoding rules | W2, BINDINGS-W5 | **done**: every field arrives, and text in UTF-8, LATIN1 and SQL_ASCII. The model of AR-12 still agrees |
| RUNTIME-W5 | `Mem`, children, `scratch`, `keep`, anchors (replaces AR-6) | W2, BINDINGS-W6 | **done**: the rejection table is a test ([`misuse`](../../tool/testing/live/misuse/)), and leaked contexts are counted after every test. One kind of context |
| RUNTIME-W6 | Take subtransactions out of the runtime | W1 | **done**: no file of the runtime names them, and `pgapi` has the three functions of 5.3 |
| RUNTIME-W7 | `Held`, `Cache`, `Session` | W5 | **done**: glue adds the parameters and the dropper. 100,000 values are each dropped once, and a trap frees none twice. `Keep` is withdrawn: a state keeps the `str` |
| RUNTIME-W8 | Stack lints: large local arrays, recursion without a check | W2 | **dropped**: a lint for recursion has to follow calls and would often be wrong, and the rest is Blood's own stack check (U5). `docs/server.md` tells authors to call `check_stack_depth` |
| RUNTIME-W9 | No-throw entry point, `CallbackSafe` | W2 | **done** (`hooks`): P15 and P20 through the real entry points. What may run in a callback is a service of `pgapi`, so one that must not run SQL cannot (07) |
| RUNTIME-W10 | `_PG_init` body with steps | W2, CODEGEN-W5 | the entry point, and hooks after all that can fail: **done**. That a load which failed starts from the beginning when it is tried again is how it works, not a gap (9, `docs/server.md`) |
| RUNTIME-W11 | Soft errors from input functions | W4 | **done**: input functions fail softly from 16 on (P14) |
| RUNTIME-W13 | Two-library, parallel-worker and replaced-library suites | W2, TOOLING-9 | parallel workers **done** (`bloodstore`, `stats`, `hits`); two libraries in one session, also of different versions of aorta, and a replaced library **done** (10.3, 10.4) |
| RUNTIME-W14 | Benchmarks for section 11 on a quiet machine, server without assertions | W2 | the costs of a call are those of section 11, and of values those of 03 section 12, each measured once. **Next version:** a run for each release that compares them |
| RUNTIME-W15 | Fault injection: fail each allocation of every test, Postgres's and Blood's | W2, TOOLING-12 | **done** (06, section 10): about 200,000 failures in `runtime/tests` and 14,000 in `bloodstore` on 18, and a sample of these on 15 to 19, macOS and Linux. The session lives, the test then runs as before, and nothing stays behind |

### Test strategy

- **Every behavior has a negative control** where one is possible, as in P2. A suite that cannot fail proves nothing.
- **State check after each test**: nest level, `CurrentMemoryContext`, `CurrentResourceOwner`, `aorta_call == NULL`, holdoff counts, and no `aorta` contexts left.
- **W15 was the most important test here.** It found two mistakes that no other test had: an error stayed in memory for good if Blood's heap ran out while it was read or built; and a subtransaction stayed open if releasing it failed, also in the recipe that we gave to authors.
- Runs use assert builds with `BLOOD_RT_SCRUB=1`, and one run uses Valgrind on Linux.

### Needed from other specs

| Spec | Need |
|---|---|
| 01 | Wrappers written with `AORTA_WRAP`; which functions are nothrow; C accessors for `volatile` globals; SQLSTATE constants |
| 03 | Reads and builders over generated wrappers; lender rules for every borrowed type |
| 04 | The entry point templates in 2.1, and the ending in 3.2; `<ext>_drop_state`; `Cache` and `Session` as parameters, and the dropper (6.4); `hand_over_softly` in input functions |
| 07 | Which functions release and which abort (2.5); which callbacks may not raise; linear results for what must be ended (5.3) |
| 06 | A version script on Linux; the state check in the test runner |
