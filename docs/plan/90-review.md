# 90. Adversarial review

Reviews `REQUIREMENTS.md`, `PROBES.md`, `PACKAGES.md` and specs 00 to 06 as they stood before 07 and `PLAN.md` existed. Sections 1 to 7 are the review as written; the specs have changed since. **[Section 8](#8-dispositions) says what was done about each finding.**

**Evidence.** Blood 0.0.19 source at commit `ffbc467`. Postgres 15.19, 16.15, 17.11, 18.6 and 19rc1 source.

- **RAN**: a small C extension, written for this review, executed on assert-enabled 15.19 and 18.6 on macOS arm64. It imitates the shapes the specs describe; no PGOOD code exists to test. Results were the same on both versions unless stated.
- **VERIFIED**: read at the symbol cited.
- **REASONED**: follows from the spec text and cited source, not executed.

The programs (V1 to V7 in [section 5](#5-probes-from-this-review)) are in local scratch space. Where V1 to V4 live on is in [PROBES.md](PROBES.md).

## 1. Verdict

The central boundary design holds: a C wrapper above, a guarded shim below, aborted frames, and errors as values. The nested SPI scenario works on paper and in the authors' probes. Linear contexts with anchored views suit Blood well.

The plan is not ready to build from, for three reasons:

1. **The specs disagree about what is built.** `PACKAGES.md` adds a generated `pgapi`, a `rules/` directory and a source analyzer. No spec designs them. R14 has no owner, and spec 01 decides the opposite of a decision recorded in `PACKAGES.md`.
2. **Some paths break the boundary's own rules.** They run Blood while Postgres is already handling an error, or after a transaction has changed. Three were reproduced in C.
3. **Two parts of the "safe" API are not safe as written**: `Kept<T>`, and the recommended recovery idiom, which swallows query cancel.

Everything is still macOS-only. The specs say so, but nothing that depends on the link model should be built before AR-2 settles Linux.

## 2. Critical

### C1. Nobody owns `pgapi`, the rules, or R14; R11 and R13 are only partly served

**Where:** `PACKAGES.md`; 00 section 2; 05 throughout; 06 section 4.2.

**Evidence.** `pgapi` appears in no numbered spec. R14 is cited only in `PACKAGES.md`. R14 wants a recorded verdict, with evidence, for every function, struct, global, hook and callback in every supported major. What exists:

- 01 section 7.2 classifies functions as throwing or not, and proves about one in nine. That is one attribute. R14 also needs ownership, nullability, lifetime, required context and lock state.
- 01's index lists unbound items with reasons. That is a start on "not looked at is not a verdict".
- 05 is a hand-designed API: fixed companion names, a struct of accessors per hook, a table of version differences typed by hand. `PACKAGES.md` says this becomes generator output "wherever it can" and does not say where that is.
- 05 section 5 supports a chosen list of hooks and leaves "all others" raw. 05 section 11.5 leaves table access methods raw. Under R14 both are valid only with a recorded verdict.

`PACKAGES.md` also retires `pgood.Backend`. Every example in 00, 02, 03, 05 and 06 uses it, and 05 section 2.2, the per-entry capability table, is built on it.

**Fix.** Write a spec for the rules and `pgapi` before any of 05 is built. It must define: the rule file format; the vocabulary of verdicts; what the analyzer can derive and what a reviewer must supply; how one rule spans majors; the generated service, hook and callback-table shapes; and the build's report of unreviewed items. Then mark each part of 05 as generated, hand-written over generated, or dropped. Settle the service names once, in 00.

### C2. Generated bindings: committed and shipped, or produced per install?

**Where:** `PACKAGES.md` ("Is generated code committed? Yes", "Do authors run bindgen? No"); 01 B2 and section 9; 06 sections 12.4 and 17.1.

**Evidence.** The three documents cannot all be right. 01 rejects committed output because layouts differ within one major. That evidence is sound: it measured `JumbleState` and `MemoryContextMethods` with and without assertions. It is also incomplete, because layouts differ by architecture. `slock_t` is `unsigned char` on x86-64 and `int` on arm64 (VERIFIED, `storage/s_lock.h`), and structs embed it. So "one committed set per major" is wrong for at least three independent reasons: assertions, ICU and architecture.

But 01's answer overrides a recorded decision, puts a 2-second-plus generator and its failure modes on every user's machine, and removes the reviewable diff of real output.

**Fix.** Keep the decision and separate what varies. Names, signatures, services, wrappers, constants and field *lists* are committed per major. Layout facts (sizes, offsets, masks, conditional fields) are a small generated file per configuration: major, architecture, assertions, ICU. Ship the common ones. At build time, compile the `_Static_assert`s that 01 section 10 already specifies; on a mismatch, regenerate only the facts, which needs clang and not the full generator. Measure how many records differ across the matrix first. If a user must run the generator at all, say so to the maintainer as a change of decision.

### C3. Blood run while Postgres is handling an error destroys that error

**Where:** 02 section 2.4 (`pgood_catch` calls `FlushErrorState`); 05 section 5 (`finally` mode, `emit_log` hook).

**Evidence.** `FlushErrorState` empties the whole error stack, not one level. 02 notes this as a feature ("clears both errors if there were two"). It is only right when no error was in flight before the frame was entered.

- **`finally` hooks.** 05 calls Blood from `PG_FINALLY`. If any guarded call in that body fails, the original error is gone, and `PG_RE_THROW` has nothing to throw. RAN (V1): the client received `XX000: errstart was not called` in place of the original `22012`.
- **Worse, the default context is wrong.** Inside `PG_FINALLY`, `CurrentMemoryContext` is `ErrorContext`. `pgood_enter` records it as `entry_cxt`, so `error_cxt` becomes its child, and the flush deletes it with the saved error inside (REASONED from `FlushErrorState` in `elog.c`). A first version of V1 that did not switch away died on `Assert(CurrentMemoryContext != ErrorContext)`.
- **`emit_log`.** This hook runs inside `EmitErrorReport`, with the message still on the stack. A caught failure inside it frees the message being reported. RAN (V2): 15.19 crashed with a segmentation fault; 18.6 printed an empty message and then failed with `pfree called with invalid pointer`. 05 gives this entry `Mem` and `Log`, both of which have guarded operations.

A body running after an error also has no usable transaction, so `Backend` is wrong for `finally` in any case.

**Fix.** Add a third wrapper class, "error in flight". For `finally`: C saves the error with 02's nested guard, flushes, restores the pre-`PG_TRY` context, runs Blood with `CallbackSafe` only, then rethrows the saved copy. For `emit_log`: provide pure Blood and nothrow shims only, with the output built in a preallocated buffer. Assert in `pgood_enter` that `CurrentMemoryContext != ErrorContext`. Add both to 05's failure matrix.

### C4. `Kept<T>` is a use-after-free in the safe API

**Where:** 05 section 2.4; relied on by 03 sections 10.4 and 11.3.

**Evidence.** `Kept<T>` is a context address and a datum. `k.view(cx)` "fails if `cx` is not the same context". That test passes in two cases where the datum is dead:

- **Reset.** A reset context keeps its address. `Mem.reset(mut cx)` then `k.view(cx)?` succeeds. The checker cannot object, because `Kept` has no anchor; that is its purpose.
- **Reuse.** Postgres keeps deleted `AllocSet` contexts on a freelist (`context_freelists` in `aset.c`). RAN (V3): deleting a context and creating another returned the same address.

A scan that keeps a value from `row_cx()` hits the first case on its next row. No `std.Unsafe` is involved.

**Fix.** Store a generation as well. On first use of a context, `keep` registers a reset callback holding a per-backend unique id. A reset or delete retires the id, and `view` compares ids. 02 already has this mechanism for `PgoodBound`. Until then `Kept.view` must require `std.Unsafe`. Add both cases to the rejection and runtime suites. No spec tests `Kept` now.

## 3. Major

### M1. The recommended recovery idiom swallows query cancel

**Where:** 00 section 3.4 ("the supported way to recover"); 02 section 5.1.

`try { pgood.subxact() { ... }? } catch { _ => 0 }` catches `57014` as well. Postgres has already cleared the pending flag, so a loop over bad rows ignores Ctrl-C and `statement_timeout`. PL/pgSQL excludes `QUERY_CANCELED` and `ASSERT_FAILURE` from `WHEN OTHERS` for this reason (VERIFIED, `exception_matches_conditions` in `pl_exec.c`). REASONED; not run.

**Fix.** On `57014`, `pgood_sub_rollback` rolls back but leaves the frame aborted, so the cancel cannot be swallowed. Provide a named opt-out. Test: a loop of failing `subxact` calls must stop within 100 ms of a cancel.

### M2. After `COMMIT` in a procedure, a trap or error can leave a subtransaction open

**Where:** 02 section 2.2, rule 4.

`pgood_leave_slow` skips the rollback loop when `PGOOD_LXID != f->lxid`. After `ProcXact.commit`, that is always so. A trap inside a later `subxact` therefore escapes with the subtransaction open. RAN (V4), with an error standing in for the trap: outside any transaction block, the session was left in "current transaction is aborted", and `ROLLBACK` then ended it with `FATAL: UserAbortTransactionBlock: unexpected state STARTED`. RUNTIME-P16 asks about the owner after a commit, and lists refreshing the frame as a fallback.

**Fix.** Make that fallback the design: the commit and rollback shims refresh `lxid`, `owner` and `nest_level` in the frame. Add "commit, then `subxact`, then trap" to P16.

### M3. `h.depth()` drifts after any query error

**Where:** 05 section 5.

The counter is "kept by the C wrapper", and `before` and `after` cost "one entry" with no `sigsetjmp`. An error in the chain jumps over that wrapper, so the decrement never runs and the depth stays too high for the life of the backend. An extension that acts only at depth 0 stops working after the first failed query. `pg_stat_statements` uses `PG_FINALLY` here. REASONED.

**Fix.** Emit `PG_TRY`/`PG_FINALLY` in C for hooks whose author calls `depth()`, with only the decrement inside. Test: depth is 0 after an error at depth 3, caught and uncaught.

### M4. The held-lock count goes stale after a trap, and misses buffer locks

**Where:** 05 section 2.6.

- Shims count held LWLock guards, and `subxact` fails while the count is not zero. A trap skips the `defer` that decrements it, and `LWLockReleaseAll` does not know about the count. As written, one trap under a lock makes every later `subxact` in that backend fail. The spec does not say who resets it.
- Buffer content locks are not mentioned. They are LWLocks through 18 (`BufferDescriptorGetContentLock`), so a subtransaction abort releases them while Blood still holds a `[u8]` view of the page. In 19 they are not LWLocks (`BM_LOCK_*` in `buf_internals.h`), so the rule, and any use of `LWLockHeldByMe`, differs by major.
- The check covers only `pgood.subxact`. SPI run while a guard is held can reach a PL/pgSQL `EXCEPTION` block, which aborts a subtransaction and releases the lock. `ExclusiveGuard.set` then writes unlocked.

**Fix.** Keep the count in `PgoodFrame`, so it dies with the frame. Count page guards too. Make `set`, `update` and page reads fail if the lock is no longer held. Refuse SPI while the count is not zero.

### M5. SPI's read-only default cannot see the function's own writes

**Where:** 05 section 3; contradicted by 06 section 8.2.

`query` always uses the active snapshot. RAN (V5): in one function, `insert` with `read_only = false` and then `count(*)` with `read_only = true` returned 0. The same count with `read_only = false` saw the rows. 06's first server test inserts a row and then expects `places()`, which reads through `Spi.get_i64`, to return 1. If `get_i64` follows `query`, as 05 implies, that test fails. pgrx users will hit this at once, because pgrx switches modes after a write.

**Fix.** Decide by declared volatility: glue tells the SPI layer whether the function is `volatile`. A volatile function takes a new snapshot for each query, as PL/pgSQL does. Keep an explicit `read_only` form. State the mode of every convenience function.

### M6. Versioned libraries cannot be updated in a session that has the old one loaded

**Where:** 04 section 9; 02 section 10.3; 05 sections 4, 5 and 7.

Two versions in one backend each define the author's settings. RAN (V6): the second library failed with `attempt to redefine parameter`, already at `CREATE FUNCTION`. So `ALTER EXTENSION UPDATE` fails in any session that has used the extension, and always under `shared_preload_libraries`. Hooks would also be installed twice, and declared shared memory would meet 05's layout-hash error. CODEGEN-P7 did not cover this: no probe under `codegen` defines a setting. 02 handles only PGOOD's own `pgood.blood_memory_limit`.

**Fix.** Refuse `versioned_library = true` with settings, hooks, shared memory, workers or preload. Or put those in a small unversioned library. Test the update in a session that has already called the old version.

### M7. "Both ends are the same library in one query" is false

**Where:** 03 section 11.3; also 05 section 12 (`GeoShared`).

A leader keeps the library it mapped. A parallel worker opens the file as it is now. RAN (V7): after the file was replaced by rename, one session's leader returned version 1 and its parallel worker version 2. Installing a new build under a long-lived session therefore sends `bind.Pack` bytes, and shared scan state, between two builds.

**Fix.** Put a build id at the head of every serialized aggregate state, plan-data blob and shared scan struct, and raise a clear error on a mismatch. 05 already does this for declared shared memory.

### M8. Glue has two incompatible signatures, and one loses errors

**Where:** 02 section 3.2 ("this is the contract with 04"); 04 section 5.1.

02's body has `mut err: u64` and returns the id of the saved error. `pgood_leave(f, rc, id)` needs it to choose among four saved errors. 04's body is `(fcinfo, args, out, isnull)` with no id. With 04's form a function that catches one error and returns another cannot say which. 03 section 3.1 follows 04.

**Fix.** Keep 04's signature. `hand_over` records the chosen id in the frame, and `pgood_leave` reads it there. Change 02's listing and `pgood_leave`.

### M9. Three designs for Blood state in C-owned memory

**Where:** 02 section 6.4; 03 section 11.2; 05 section 2.4; 04 section 7.4.

02 uses a `std.hot` box and says a trapped box can never be freed. 05 wraps it in `Slot<T>` and frees it. 03 parks bytes in palloc memory as `Held<T>`. 04 says owned aggregate state is refused. 02 wants one `<ext>_drop_state(kind, handle)`; 03 wants one `<ext>_drop_<type>` for each type.

**Fix.** One owner, 02. 03's probes make `Held<T>` the stronger base: no slot limit and no lost slot. Add a type tag and a busy flag to its header, which recovers what `std.hot` checks. Use it everywhere, and drop `Slot` and the box. If `std.hot` stays for scans, say why in one place.

### M10. `packed` types cannot evolve

**Where:** 03 section 9.1; 04 section 11.2.

`bind.Pack` output is on disk. The version byte belongs to PGOOD's encoding, not to the author's struct. 04 makes any change to a stored struct's fields an error. So an author can never add a field to a packed type. pgrx's default CBOR storage names its fields, so an added optional field can still read old rows (expected from serde; not run). No spec mentions it.

**Fix.** Store an author-level version and generate a decoder for each released shape from the snapshots 04 already keeps, with an author-supplied `upgrade(old) -> new`. Or make tagged CBOR the default for `packed`. Test by reading values written by the previous release.

### M11. Static plans and cached OIDs outlive the extension's types

**Where:** 05 section 3 (`StaticPlan`); 03 section 10.7.

A plan kept in a C static has fixed argument OIDs. After `DROP EXTENSION` and `CREATE EXTENSION` in one session, an extension type has a new OID and the kept plan is permanently wrong. Postgres revalidates the query, not the argument types the caller supplied. No spec tests this. REASONED.

**Fix.** Key the plan by resolved argument OIDs, re-resolve on `TYPEOID` invalidation, and free and re-prepare on a change. Test drop and recreate in one session, for plans, enum maps and call-site caches.

### M12. Work items overlap and form cycles

**Where:** the work item tables.

| Same work | Items |
|---|---|
| `frame.c` | AR-4, RUNTIME-W2 |
| Projector | AR-5, TOOLING-5 |
| Workspace assembly | AR-7, TOOLING-6 |
| Link and export audit | AR-8, TOOLING-7 |
| `Context`, `Error`, services | AR-6, RUNTIME-W4 to W6 |
| Aggregates | CODEGEN-W8, TYPES-W15 |

Cycles: CODEGEN-W4 needs "03", while TYPES-W3 needs "04". CODEGEN-W7 needs 03's `StableHash` (TYPES-W13), which needs "04". RUNTIME-W7 needs 04's drop glue, and CODEGEN-W5 needs "02". Dependencies on a whole spec hide these. 06 section 17.2 has a sound bootstrap order that the item tables do not follow.

**Fix.** `PLAN.md`, which does not exist yet, should merge the duplicates, give each item one owner, and replace every "needs 03" with an item ID. It must also trace R11 to R14, which no document does.

## 4. Minor

| # | Where | Problem | Fix |
|---|---|---|---|
| m1 | 02 section 5.3 | "19 makes failure there FATAL." `ExitOnAnyError` is set from **17** (VERIFIED, `BeginInternalSubTransaction` in 17.11, 18.6 and 19rc1). Three majors are affected, not one. | Correct it. RUNTIME-W15 must expect a lost session for faults inside this shim on 17 and later. |
| m2 | 04 section 3 | "Blood's compiler parser is not a library." 06 linked it (TOOLING-R5). | Adopt `tool/source`; delete 04's parser. |
| m3 | 03 section 10.7, 05 section 8 | 03 checks `EXECUTE` because "a safe API must not become a way around `GRANT`". `Storage.open`, `insert` and `delete` check nothing, and say nothing of row security. | Apply one policy: check by default, with a named bypass. |
| m4 | 05 section 2.2 | A decoder that calls SPI "does not compile", but `pgsys.Raw` bypasses the table. The text says so once; the decisions table does not. | Qualify decision 4. |
| m5 | 00 section 2.1, 01 X2 | A package without `ffi` can call raw externs with bad integers. With 471 per-header services, the lint must match a generated list, not one name. | Generate the lint's list. Test it. |
| m6 | 06 section 13, 00 section 7 | `[[library]]` has no work item, no tests, and no answer for two libraries that need different versions of a third. | Add an item, or defer it openly. |
| m7 | all | There is no equivalent of Cargo features. `@pg.only` gates by major alone, not by minor, server option or author choice. pgrx users will ask. | Record it as unsupported, or add `@pg.only(feature: ...)`; the projector could do it. |
| m8 | 03 section 17.3 | `Rows` names both the SPI result and the set-returning sink. | `SpiRows`, as 03 proposes. |
| m9 | 05 section 14 | About half of the parity table is P0. That does not define a first release. | Reduce P0 to what the five main examples need. |
| m10 | 00 sections 3.3 to 3.5 | Known wrong, as 02 section 15 and 05 section 16 say (aborted level 0, unguarded copy, no holdoff restore). | Update 00 before anyone builds AR-4 from it. |

### Over-designed

- **Allocator interposition (02 section 6.6).** It overrides `malloc` and `mmap` at link time to report bytes. It is unproven on Linux and conflicts with sanitizers. Trap counts are enough at first. Defer it.
- **Three tricks that rely on undocumented layout** (00 `Lent`, 03 `fill`, 03 `Held`). `Lent` is unavoidable. `fill` aims a Blood `Vec` header at palloc memory to save one copy, when positional writes already avoid that copy. Ship without `fill` and measure.
- **`.deb` and `.rpm` output, three editor extensions and a self-dispatching launcher** can follow a working `new`, `test`, `package` loop.
- **Drafted upgrade scripts (04 section 11.2)** are far more work than `verify`, which gives most of the safety. Build `verify` first.

Not over-designed, though they look it: tombstones, images, per-entry services and the fault sweep. Each answers a failure someone reproduced or a class of bug nothing else finds.

### Features with no test strategy

`Kept<T>`; `finally` and `emit_log` under failure; `h.depth()` after errors; versioned libraries with settings; library replacement under a live session; `[[library]]`; `pgood vendor`; everything in `pgapi` and `rules/`.

## 5. Probes from this review

| ID | Program | Result |
|---|---|---|
| V1 | Raise an error; in `PG_FINALLY`, catch a second one as `pgood_catch` does | Original lost: `errstart was not called` |
| V2 | `emit_log_hook` that catches an error the same way | 15.19: segmentation fault. 18.6: blank message, then invalid `pfree` |
| V3 | Delete a context, create another, compare addresses | Same address |
| V4 | Procedure: commit, begin an internal subtransaction, fail | Session stuck in an aborted state; `ROLLBACK` is `FATAL` |
| V5 | Insert, then count with `read_only` true and false | 0 when true; rows visible when false |
| V6 | Two libraries that define one setting | Second fails to load |
| V7 | Replace the library file, then run in leader and parallel worker | Leader 1, worker 2 |

## 6. Scenario traces

| Scenario | Result |
|---|---|
| ERROR in SPI, called from Blood, called by Postgres from another Blood call | **Holds.** The inner wrapper rethrows to the outer guard. The outer trap record is cleared when the outer export returns normally (VERIFIED, header of `cdylib_embed.blood`), so a recovered inner trap is not reported twice. Fails only through M8 when more than one error is saved. |
| Trap while holding an LWLock or buffer pin | Postgres resources are released by the abort. PGOOD's own count is not (M4). |
| Hook chain across two PGOOD extensions | Holds for `before`, `after` and `around`, because each library has its own frame stack and every wrapper pops. Breaks for `finally` (C3) and `depth()` (M3). |
| Query cancel in a long loop | Arrives if the loop checks. Can be swallowed by `subxact` (M1). |
| Set-returning function abandoned early | Materialize: nothing is left. Per call: the state is released (TYPES-P17, RAN). |
| Cached plan or custom type across an upgrade | M6, M10, M11. The symbol rule and tombstones in 04 cover the rest well. |
| Parallel worker loading the library | Loading works. Version skew does not (M7). |
| Borrowed datum outliving its context | Rejected for anchored handles. Not for `Kept<T>` (C4). |

## 7. VERIFIED claims re-checked

| Claim | Result |
|---|---|
| `std.Unsafe` only for std, the compiler and local `ffi` packages (`provide_unsafe_pkg_ok`) | Correct |
| Traits cannot declare `needs` | Correct (`compiler/resolve/items.blood`) |
| `Process.run` captures at most 128 MiB | Correct |
| x86-64 builds default to AVX2 | Correct (`docs/blood-defaults.md`) |
| `errfinish` zeroes `InterruptHoldoffCount` | Correct, 15.19 and 18.6 |
| Subtransaction abort calls `LWLockReleaseAll` | Correct, 17 to 19 checked |
| `fmgr_c_validator` always looks up the symbol | Correct |
| At most 10 relcache callbacks | Correct |
| 15 has no `no_relocate` | Correct |
| `BeginInternalSubTransaction` failure is `FATAL` in 19 | Understated: 17 and later (m1) |
| Serialized aggregate state never crosses library versions | Wrong (M7) |
| Blood's parser cannot be linked | Wrong (m2) |

RAN claims in the specs were not repeated, apart from the overlaps above.

## 8. Dispositions

Written while reconciling the specs. **Fixed** means that the affected specs now say something else, and where the finding was about behavior, how the new design was checked. **RAN** here means a C stand-in, since removed, on assert builds of all five majors, macOS arm64, unless it says otherwise; F1 to F10 are in [PROBES.md](PROBES.md). None of the fixes has run as Blood under generated glue, because that does not exist; [PLAN.md](PLAN.md)'s exit criteria for M1 to M4 repeat them.

### Critical

| # | Disposition | What changed |
|---|---|---|
| C1 | **Fixed** | New spec [07](07-rules-and-pgapi.md) owns `pgapi`, the rules, R11, R13 and R14. 05 section 0 marks each part as generated, hand-written or dropped. `pgood.Backend` is gone from every document; 00 section 5 names the services. The generated shape compiled, ran and refused eight wrong programs (F7), checks at full size in under 3 s (F8), and the source analysis works over all of 18.6 (F9). |
| C2 | **Fixed another way** | The maintainer settled it with R15: bindings are generated per install and never shipped. The proposed fix, committing most of it and shipping common layouts, is **rejected** for that reason. The finding's evidence, that layouts differ by assertions, ICU and architecture, is what supports R15. A list of each major's API is still committed for review. 00, 01, 06 and PACKAGES agree. |
| C3 | **Fixed**, RAN (F1, F2) | A third wrapper class for an error in flight: 02 section 8.1. `finally` saves the error first and gets `CallbackSafe` only. `emit_log` gets no services and a fixed buffer. Entering a frame asserts that `ErrorContext` is not current. The Blood form of the log hook is **open** as RUNTIME-P20. |
| C4 | **Fixed**, RAN (F5) | `Kept<T>` holds a generation that a reset or delete retires: 02 section 6.7, which now owns the type. Later: `Kept<T>` was dropped as a run-time check; 6.7 uses types instead. |

### Major

| # | Disposition | What changed |
|---|---|---|
| M1 | **Fixed**, RAN (F3, then in Blood in `runtime/cancel`, which found that a loop could ignore the refusals forever) | `57014` rolls back and leaves the frame aborted. `pgood.subxact_any` is the named opt-out. 02 section 5.1; exit criterion of RUNTIME-W6. |
| M2 | **Fixed**, RAN (F4) | A stronger rule than proposed: rollback always runs to the recorded floor, and the owner is restored only if the transaction is still the same one. Refreshing the frame in the commit shim is RUNTIME-P16's fallback. 02 section 2.2. |
| M3 | **Fixed**, RAN (F10) | As proposed: `PG_FINALLY` around the decrement, only for hooks that call `depth()`. 05 section 5. |
| M4 | **Fixed another way**, RAN (F6) | No count of our own. `InterruptHoldoffCount` is raised by LWLocks and page locks on every major and is reset by the server's own error handling. `subxact` and SPI refuse while it is not zero, and writes check that the lock is still held. 02 section 5.2, 05 section 2.6. |
| M5 | **Fixed** | `read_only` goes by the declared volatility, as in PL/pgSQL, by maintainer decision. It replaces an earlier one for pgrx's way. There is no form that chooses it for one query. 05 section 3. |
| M6 | **Fixed**, in another way | The refusal at build time was dropped: many extensions have settings, and those who run servers want this for them too. A library with a `_PG_init` refuses to load where another version is loaded, before it defines anything, and says to reconnect or restart. 04 section 9; tested on 15 and 18 with and without a setting. |
| M7 | **Fixed** | A build id heads every serialized state, plan-data blob and shared scan struct; a mismatch is `55000`. 02, 03 section 11.3, 04, 05 sections 11 and 12. Not run; RUNTIME-W13 replays V7. |
| M8 | **Fixed** | 04's signature. `hand_over` records the chosen error in the frame. 02 sections 2 and 3. |
| M9 | **Fixed** | 02 owns `Held<T>`, with a type tag and an empty mark. Boxes and `Slot` are gone, and there is one `<ext>_drop_state(kind, addr)`. |
| M10 | **Out of scope** | Changing the shape of stored values is the extension author's responsibility, by maintainer decision (REQUIREMENTS.md). |
| M11 | **Fixed in design, open as a test** | Plans, enum maps and function lookups are tied to resolved OIDs and re-resolved after an invalidation. 05 section 3, 03 sections 7.8 and 10.7. TYPES-P19 has not run. |
| M12 | **Fixed** | Duplicate items merged, one owner each. Dependencies name items. PLAN.md assigns all 129 to milestones and traces R1 to R16. A script found no cycle and no dependency on a later milestone. |

### Minor

| # | Disposition | What changed |
|---|---|---|
| m1 | **Fixed** | 02 says 17 and later. Checked again: `ExitOnAnyError` is in `xact.c` of 17.11, 18.6 and 19rc1, and not in 15.19 or 16.15. RUNTIME-W15 expects a lost session there. |
| m2 | **Fixed** | 04 uses `tool/source`; its own parser is the fallback. |
| m3 | **Fixed another way** | One policy, in 05 section 2.9, with a split: generated functions behave like C and say that they check nothing; hand-written conveniences that stand in for SQL check by default, with a named bypass. Adding checks to every generated function would make `pgapi` differ from the C API it documents. |
| m4 | **Fixed** | 05's decision 4 says that raw access bypasses the table. |
| m5 | **Fixed** | The lint reads the generated list of shim services. 00 section 2.1, 06 section 6.5. |
| m6 | **Deferred openly** | `[[library]]` is TOOLING-23, after 1.0. The key is refused until then. |
| m7 | **Recorded as unsupported** | `@pg.only(feature: ..)` is reserved. A question for the maintainer in PLAN.md. |
| m8 | **Fixed** | `SpiRows`. |
| m9 | **Fixed** | P0 is now what the five main examples need, which is milestone M4. |
| m10 | **Fixed** | 00 sections 3.3 to 3.5 match 02. |

### Over-designed

| Item | Disposition |
|---|---|
| Allocator interposition | **Deferred.** 02 section 6.6 keeps the design; trap counts come first. |
| `fill` | **Back in 1.0.** Deferred until measured; TYPES-P14 then showed positional writes at 3.5 times the cost of C on release servers, and `fill` equal to C. |
| `Lent`, `Held` | **Kept**, as the review expected. Each has a conformance probe. |
| `.deb`, `.rpm`, editor extensions, launcher | **Deferred** to M8, as separate items. |
| Drafted upgrade scripts | **Deferred** to M8. `verify` is in M7. |

### Features with no test strategy

| Feature | Test now assigned to |
|---|---|
| `Kept<T>` | RUNTIME-W7, F5 through the Blood API |
| `finally` and `emit_log` under failure | RUNTIME-W9; rows in 05's failure matrix |
| `h.depth()` after errors | API-6 |
| Versioned libraries with settings | tested on 15 and 18: the update in a session that has used the old version is refused, and works in the next |
| Library replacement under a live session | RUNTIME-W13 |
| `[[library]]` | TOOLING-23 |
| `pgood vendor` | TOOLING-19 |
| `pgapi` and `rules/` | RULES-W1, W2, W5 to W8, W11; the rejection suite, AR-9 |

### Declared conflicts between specs

| Declared in | Subject | Settled as |
|---|---|---|
| 01 | shipped or generated bindings | generated per install (C2) |
| 02, 05 | frame details in 00 | 00 changed to match 02 |
| 03 Y1 to Y5, 17.3 | `Copy` handles, pure traits, `cx`, set-returning functions, state, `Pass`, names | adopted, with `Held` used everywhere |
| 04 X1, 05 item 4 | traits cannot have effects | 03 section 3 owns the conversion model |
| 05 item 6 | who owns sets and triggers | sets 03, triggers 05 |
| 06 section 18 | image installs, non-ASCII gates, gates before parsing, batches, parser, CPU baseline | adopted in 00 and 04 |

### Still open

- **Everything on Linux** (PLAN.md, M0).
- M11's test (TYPES-P19), C3's log hook in Blood has since run (RUNTIME-P20).
- M5 and M7 are designs whose fixes have not run in any form.
- R14's work itself: 07 defines it, and no rule has been written.
