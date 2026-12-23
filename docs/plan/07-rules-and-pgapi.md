# 07. Rules and pgapi

How PGOOD learns the contracts of Postgres's internal API and generates Blood that states them, so that the compiler refuses misuse. It owns R11, R13 and R14, and serves R4 and R8. It defines the rule files, the vocabulary they use, what a tool derives and what a person decides, and the shape of the generated `pgapi`.

[01-bindings.md](01-bindings.md) reads headers and emits `pgsys`. This document takes the same model, adds the rules, and emits `pgapi`. [02](02-runtime-safety.md) owns the wrappers and `Held`; [05](05-postgres-api.md) owns the hand-written parts of the server API.

**Evidence.** Blood 0.0.19; Postgres 15.19, 16.15, 17.11, 18.6 and 19rc1. **RAN**: compiled and executed, or for a tool, run over real source, on macOS arm64. **CHECKED**: accepted or rejected by `blood check`. **VERIFIED**: read at the symbol cited. **ASSUMED**: has a probe in section 9. F7 to F9 are in [PROBES.md](PROBES.md).

## 1. The problem and the answer

A C prototype says `Relation table_open(Oid relationId, LOCKMODE lockmode)`. It does not say that the result must be closed with `table_close` and the same lock mode, that it is never null, that the call needs a transaction, that it can raise an error, or that it checks no privileges. A good wrapper needs all five.

There are about 9,900 functions in the server headers of 18.6. Writing wrappers by hand for five majors is what R13 forbids. Deriving everything from the headers is not possible, because the facts are not there. Most of them are in the **source**: in the function, in its assertions, and in what every caller in core and contrib does with the result. So PGOOD infers them by program (section 4). What cannot be inferred is **data**, a rule written once for all majors. The code is generated from headers, inferred contracts and rules.

**Infer first, draft what is left.** Until M0 this document had agents draft every rule and used the analyzer to check them. RULES-P8 measured the reverse on 18.6, for the 8,086 functions that are not SQL-callable: 84% get a signature with nothing left open, 56% without a guess that errs on the strict side, and 48 of 58 complete signatures in a random sample were right in every part. A module for `table.h`, `bufmgr.h`, `syscache.h` and `genam.h`, written from inferred facts alone, compiles and refuses 16 of 21 misuses. A complete signature is not a complete contract: page locks, lock modes and outputs that are valid only on some status are not inferred yet. Sections 4 and 8 are being rewritten around this.

The surface is large but not uniform, which is what makes this tractable. Counted by regular expression over 18.6's headers, approximate:

| Group | Functions | What a rule must add |
|---|---|---|
| SQL-callable, `Datum f(PG_FUNCTION_ARGS)` | 2,960 | nothing for each: one class rule (3.6) |
| No pointer or handle in or out | 1,800 | usually only the required state |
| Pointers in, none returned | 3,500 | nullability, whether an argument is kept or consumed |
| Returns a pointer or handle | 1,620 | also who owns it and how long it lives |

The five majors share most of it: 8,748 functions exist in all five, and 89% of those have the same declaration in each (P5). A fact about `table_open` is written once.

## 2. Rule files

```text
rules/
  headers.toml              header exceptions: order, skip, extra includes (01, section 3.3)
  macros.toml               signatures for macros worth calling (01, section 7.3)
  classes.toml              rules that match many items by pattern
  items/<header>.toml       rules for single items, one file per C header, e.g. items/access_table.toml
  callbacks/<Struct>.toml   one file per callback table
  hooks.toml                one entry per hook variable
  entries.toml              what is legal at each kind of entry (5.7)
  facts/<major>.jsonl       analyzer output (section 4): generated, committed, never edited
  api/<major>.txt           the index of each major's API (01, section 9): generated, committed
```

They are TOML because `pkg/toml` keeps comments and order when a tool edits a file (RAN, 06). They are data, not Blood: nobody compiles them, and a tool can check, rewrite and count them.

```toml
# rules/items/access_table.toml
[table_open]
verdict  = "wrapped"
returns  = { owned = "table_close", with = ["lockmode"] }
requires = "transaction"
wrapper  = "guarded"
documents = ["Checks no privileges.", "The lock is held until the transaction ends, unless the relation is closed with its mode."]
evidence = [
  { source = "src/backend/access/table/table.c", symbol = "table_open", note = "errors if missing or not a table; never NULL" },
]
reviewed = "agent:draft, human:class"

[try_table_open]
like     = "table_open"
returns  = { owned = "table_close", with = ["lockmode"], nullable = true }

[table_openrv_extended]
like     = "try_table_open"
params   = { relation = { borrowed = true } }
```

- **`like`** copies another item's rule; keys given here win.
- **`majors = "15..18"`** limits an entry. A rule without it covers every major that has the item. When a contract really changed, two entries with adjacent ranges say so. An entry whose range matches no major is an error.
- **Order of precedence:** item, then class, then analyzer fact, then default. A class rule never overrides an item rule. Two class rules that match one item and disagree are an error.
- **Parameters are named, with a position check.** Postgres renames parameters now and then. If a rule's name is missing in some major the tool reports it and proposes the new name.

### 2.1 Verdicts

Every function, struct, global, hook, callback and macro in the server headers of every supported major has exactly one:

| Verdict | Meaning |
|---|---|
| `wrapped` | Appears in `pgapi` with the shape its rule describes. It is always in `pgsys` too. |
| `raw` | In `pgsys` only. The reason says why the types of section 3 cannot describe its use, for example "returns a pointer into a buffer whose pin the caller must track". Being risky is not a reason. |
| `omit` | In neither. For things that cannot work from an extension: `*Main` functions, `va_list` variants, frontend declarations, symbols the server does not export. |

`raw` and `omit` need a reason from a fixed list plus a sentence. **`raw` is a respectable answer.** A wrapper that lies is worse than none, and R4 keeps the item reachable. "Not looked at" has no spelling: an item with no verdict is reported by every build, and fails PGOOD's CI (section 7).

### 2.2 Evidence

Each rule cites at least one of:

| Kind | Contents | Goes stale when |
|---|---|---|
| `source` | repository path, symbol, short note | the definition's hash changes in any major it covers |
| `analysis` | the analyzer fact relied on | the fact changes |
| `test` | a test in the generated suite | the test fails |
| `doc` | header comment or manual section | the cited comment's hash changes |

The tool stores, for each major, a hash of the cited definition with comments and whitespace removed. A new minor or major that changes it reopens the rule: the item keeps its old verdict but is listed as *stale*, with the diff. That is the mechanism that makes a new Postgres release a review of differences and not a new survey.

A class rule cites evidence for its pattern, and names three or more members that were read in full.

## 3. Vocabulary

A rule can say only these things. **A misuse is met in one of two ways: a type or signature that makes it fail to compile, or a sentence of documentation.** PGOOD adds no check at run time that Postgres does not make itself ([REQUIREMENTS.md](REQUIREMENTS.md)).

### 3.1 Results

| `returns` | Generated type | Example |
|---|---|---|
| `{ copy = true }` (default for by-value results) | the value | `get_rel_namespace` |
| `{ owned = "f", with = [..] }` | a `linear` struct; the compiler demands that it is passed to `f`. It borrows each argument marked `kept = "result"` (3.3) | `table_open`, `SearchSysCache1` |
| `{ allocated = "current" }` | `Ref<T> from { cx }`; the call gains a `cx` parameter and runs with `cx` current | `get_rel_name`, `list_copy` |
| `{ borrowed = "param" }` | `Ref<T> from { param }` | `RelationGetDescr` |
| `{ borrowed = "call" }` | valid until the next call of a named function; `raw` unless the wrapper copies | `format_type_be` static buffers |
| `{ static = true }` | `Ref<T>` with no lender, for memory that lives as long as the backend | node method tables |
| `nullable = true` with any | `Option<..>`. On a function that returns `bool`, false is `None` | `get_rel_name`, `index_getnext_slot` |
| `none = "InvalidOid"` | `Option<..>` for a by-value result with a value that means "none" | `get_relname_relid` |
| `{ status = ".." }` | `bool` or an enum of the C values | `ConditionalLockRelation` |

A nullable result that no rule or fact has marked is the most likely wrong wrapper, so the analyzer looks for it (4) and an unmarked pointer result is never silently treated as non-null: without evidence the generated type is `Option`.

- **After false or NULL there is nothing to read.** Outputs, and a row lent by a slot, exist only inside the `Option`. After `index_getnext_slot` returns false, the C slot holds a row that never existed (RAN, [`probes/rules/misuse`](../../probes/rules/misuse/)); no Blood value leads to it.
- **A flag that says how to read the result becomes part of its type.** `index_getnext_slot` returns `.Exact(row)` or `.Recheck(row)`, from `status = "scan->xs_recheck"`, so an author has to say what happens in the second case.
- **An owned object may arrive through an output parameter.** A parameter with `out = true` takes the keys of this table.
- **Ownership that depends on another output**, such as `shouldFree` of `ExecFetchSlotHeapTuple`, is `raw`. So is a function that returns a pin and a lock together. `pgood` offers the pin and the lock as two handles, and the second borrows the first (05, section 8).

### 3.2 Wrapper class

02 defines the classes and 01 emits the shims. The rule chooses.

| `wrapper` | Use | Needs |
|---|---|---|
| `guarded` | the default | nothing |
| `nothrow` | cannot reach an error on any path, allocation included | an analyzer proof in every major, or a stated argument and a second reviewer |
| `cleanup` | releases something and may run in `defer`; 02 says what it does after a caught error | the release function of some `owned` result |

`table_close` and `ReleaseSysCache` are `cleanup`. "Can it raise an error" is never left to intuition: `bms_is_member` can (F9).

### 3.3 Parameters

| Key | Meaning | Generated |
|---|---|---|
| `borrowed = true` (default for pointers) | read during the call only | `Ref<T>`, or a view of an owned handle |
| `consumed = true` | the callee frees or keeps it for good | `move` |
| `kept = "context"` | stored in memory that lives as long as that context | the argument must be anchored to that context |
| `kept = "result"` | the result points at it, or caches something made from it | the result borrows it |
| `fixed = ".."` | the author does not choose it. A C constant, or a value that a handle remembers, such as `"indexInfo.index"` | no parameter; the shim passes the value |
| `type = ".."` | a narrower type than C's, here or in `returns`: see below | that type |
| `nullable = true` | NULL is allowed and means something | `Option<Ref<T>>` |
| `out = true` | written by the callee | becomes part of the result tuple |
| `len = "param"` | pointer and length pair | `[T]` or `[u8]` |
| `mutates = [..]` | names borrowed results that this call makes stale | the handle is taken `mut`, so the checker rejects earlier borrows |
| `text = true` | a C string | `str`, converted once |

`majors` limits one parameter too, for those that only some majors have: `flags = { fixed = "0", majors = "19" }`.

`mutates` is how scans work: `heap_getnext` takes `mut` scan and lends a tuple from it, so holding the previous row across the call is a borrow error.

**Narrower types carry a condition from the call that establishes it to the call that needs it.** They come only from operations that yield one, so nothing is tested when they are used. All were checked with `blood check` ([`probes/rules/misuse/types`](../../probes/rules/misuse/types/)).

| Type | Comes from | Needed by |
|---|---|---|
| `Relation<L>`, with the lock mode as a type | `table_open(oid, AccessExclusive {})` | `FlushRelationBuffers` takes `Relation<AccessExclusive>`; `index_insert` needs a mode that is marked `Writes` |
| `MvccSnapshot` | `GetActiveSnapshot`, `GetTransactionSnapshot`, `GetLatestSnapshot`. Every `PushActiveSnapshot` in core passes one of these, a query's snapshot or one handed down from them. `SnapshotSelf`, `SnapshotAny` and dirty snapshots are plain `Snapshot` | `index_beginscan_bitmap` |
| `BitmapScan` | `index_beginscan_bitmap` | `index_getbitmap`; no row can be fetched from it |
| `NextTid`, used once | `index_getnext_tid` | `index_fetch_heap` |
| `LockedPage` | an exclusive content lock | `MarkBufferDirty`, `MarkBufferDirtyHint` |

A lock mode known only at run time gives `Relation<AnyLock>`, which has no `Writes`. Blood's service operations cannot be generic, so those over a lock mode are plain functions that call one.

### 3.4 Callback tables

A callback table is a struct of function pointers that Postgres calls. Its rule says, for the struct:

| Key | Meaning |
|---|---|
| `obtained` | how Postgres gets it: a SQL handler function, a registration call, a library symbol |
| `state` | where the author's state is parked: the C member that points at it, and the context that bounds it |
| `creates`, `ends` | the member that makes the state and the one after which it is gone. A table whose members work on several states, such as an index build, scan and vacuum, lists each. |
| `wraps` | hand-written `pgood` types that stand in for C parameters, such as `SlotWriter` and `PluginOut` |
| `groups` | members that must be given together, such as the four direct-modify callbacks |

and for each member: `required` or `optional`, with evidence; every key of 3.1 and 3.3 with the roles reversed, since here Postgres is the caller; the entry kind (5.7) that fixes which services exist; and `default`, what Postgres does when it is NULL.

C does not mark required members. The evidence is a caller that tests for NULL or does not, or an `Assert` such as those in `GetTableAmRoutine` (VERIFIED, 18.6) and, from 19, `GetIndexAmRoutine` (VERIFIED, 19rc1).

### 3.5 Required state

| `requires` | The function may be called | Service group |
|---|---|---|
| `anytime` | in any normal entry, with no transaction | `anytime` |
| `session` | when attached to a database; may read the syscache in a transaction only | `session` |
| `transaction` | in a live transaction | `transaction` |
| `snapshot` | with an active snapshot too | `transaction`; the need is documented |
| `callback_safe` | also while committing, aborting or handling an error | `CallbackSafe`; must be `nothrow` |

One header can hold functions of different groups. Its service is then split by group: `pgapi.miscadmin` and `pgapi.miscadmin_tx`. Most headers need one. Otherwise the unit is the header, which answers R11: neither one catch-all service nor a division by reading and writing.

**What no type can say is documented.** `documents` is a list of sentences, each with its own `majors` if needed: locks taken and when they are released, privileges that are not checked, and conditions the author must meet. An empty list means "none found", never "none". A missing list is an error.

### 3.6 Class rules

```toml
# rules/classes.toml
[[class]]
name     = "sql-callable"
match    = { returns = "Datum", params = "FunctionCallInfo" }
verdict  = "wrapped"
shape    = "builtin"            # typed through pg_proc: pgapi.builtins.upper(cx, t, collation)?
requires = "transaction"
evidence = [{ source = "src/backend/utils/fmgr/fmgr.c", symbol = "DirectFunctionCall1Coll" }]
sample   = ["upper", "int4pl", "numeric_add", "jsonb_object_field"]

[[class]]
name     = "copy-node-field-getters"
match    = { name = "get_*", header = "utils/lsyscache.h", returns = "char *" }
returns  = { allocated = "current", nullable = true }
```

`builtin` takes argument and result types, strictness and collation use from `pg_proc.dat`, joined through `pg_proc.prosrc`. A function whose SQL signature uses `internal`, or which returns a set, gets `raw` with that reason from the same class.

Other classes expected to pay: list functions, `make*` node constructors, `*_internal` functions, I/O functions, `Assert*` helpers, `*ShmemSize` and `*ShmemInit`, resource owner internals, and each header that belongs to one subsystem extensions cannot use.

### 3.7 A whole rule

```toml
[index_insert]
verdict   = "wrapped"
returns   = { status = "false means recheck later, for UNIQUE_CHECK_PARTIAL only" }
requires  = "transaction"
wrapper   = "guarded"
params    = { indexInfo = { type = "IndexInfo<L: Writes>" }, indexRelation = { fixed = "indexInfo.index" } }
documents = ["The values and the TID must belong to the same row.", "Checks no privileges."]
```

## 4. What the analyzer derives

[`tool/analyze`](../../tool/analyze/README.md) reads Postgres **source** with clang. It runs when PGOOD is developed, once per major and minor adopted, and its output in `rules/facts/` ships with the tool. A user's machine never runs it and does not need Postgres source.

**How it works (RAN on all five majors).** The build's own lists of linked objects pick the files, `src/port` and `src/common` included, so the source tree must be configured and built. Clang turns each file into LLVM IR at `-O1` without inlining, and each header with `static inline` functions too. The analyzer joins the calls of all files into one graph and works backward from the jump.

| | 15.19 | 16.15 | 17.11 | 18.6 | 19rc1 |
|---|---|---|---|---|---|
| Files, headers | 795, 86 | 811, 111 | 831, 118 | 861, 131 | 884, 140 |
| Functions | 17,370 | 18,537 | 19,398 | 20,271 | 21,027 |
| Can raise an error | 13,126 | 14,091 | 13,658 | 14,160 | 14,667 |
| Reach only a function pointer; count as "can" | 674 | 629 | 1,669 | 1,764 | 1,783 |
| Cannot | 3,570 | 3,817 | 4,071 | 4,347 | 4,577 |
| Facts for public functions: size, and with `gzip -9` | 1.8 MB, 239 kB | 1.9 MB, 246 kB | 1.9 MB, 259 kB | 2.0 MB, 272 kB | 2.1 MB, 278 kB |

The jump in the fourth row is `palloc`: from 17 on, its error is raised behind the memory context's function pointer. A run takes 13 to 45 s, depending on what else the 12 cores are doing. Every file that is not analyzed on its own has a reason in the output, a file of the server that does not compile fails the run, and every function that the five servers export has a fact ([`probes/rules`](../../probes/rules/)).

**F9's first numbers were wrong in three ways.** Its script reproduces exactly on 18.6 (23,803 functions, 19,924 can, 2,655 cannot), and compared by name with the analyzer:

- 8,663 of its "functions" were pieces that LLVM split off (`name.cold.1`), 8,627 of them among those that can.
- It called 241 functions safe that are not, `appendStringInfo` among them. It did not look at `src/port` and `src/common`, and took any function it had not seen for harmless. 226 of the 241 reach an error, 15 a function pointer.
- It merged `static` functions with the same name in different files. That made 22 functions look worse than they are.

A wrong "cannot" would have left out a guard, so the rule is now that anything unknown counts as "can".

| Fact | How | Strength, 18.6 |
|---|---|---|
| Can raise an error, and through which call | the call graph reaches a jump, a function pointer or an unknown function | "cannot" is proven for that build; `--why` prints the path |
| What it raises | level, SQLSTATE and message of each `ereport` in the function itself | direct |
| Returns NULL, itself or by passing on another's | the returned value traced back through the function, past the tests that rule NULL out | "itself": no clear mistake in 46 sampled; "passes on": 8 wrong of 53, where a flag argument excludes NULL. Together about 96%. Never proves absence |
| Allocates its result: always or sometimes, in the current context or another | the same trace reaches `palloc` and friends | "always": no mistake in 94 sampled. "Sometimes" says little: `relation_open` |
| Asserts on arguments | the text of each `Assert` | direct; only in a build with assertions |
| Stores an argument, and in which other argument | the pointer is written to memory that is not a local, here or in a callee | a hint: true of 1,101 public functions, often of a cache or a scan's own bookkeeping. Not measured |
| Frees an argument | it reaches `pfree` or `repalloc` | a hint, not measured |

**Dropped: "takes locks" and "checks privileges".** Error reporting itself reaches locks and catalogs, so about 14,100 of the 20,271 functions of 18.6 reach each of them. The list of direct calls (`--calls`) answers the useful part. **Not built:** whether a caller tests a callback for NULL, which needs the names of struct members, and pairs of acquire and release functions.

Facts describe one build: code behind an option that build lacks is not seen, so the header line lists the options. Loadable modules (`plpgsql`, `libpqwalreceiver`) are not analyzed. Between 17.11 and 18.6, 1,098 of about 11,500 lines changed or appeared; between 18.6 and 19rc1, 1,395 of about 11,800.

**Derived facts never decide by themselves, with one exception.** They fill in a draft, contradict a wrong rule, and mark a rule stale. The exception is a fact that makes the wrapper more careful: "can throw" forces a guard, and "may return NULL" forces `Option`, whatever the rule says. To overrule either, a rule must name the fact and give an argument.

What stays with a reviewer: whether a borrowed pointer survives the next call, which context an allocation belongs to when it is not the current one, whether an argument is retained indirectly, and whether the function makes sense to call from an extension at all.

## 5. Generated shapes

`pgapi` is one package, generated per install beside `pgsys` (01, section 9). F7 compiled and ran this shape in miniature, with C stubs in place of Postgres; F8 checked it at full size.

### 5.1 Services

One per header, named after its path: `access/table.h` is `pgapi.access_table`. C names are kept, so the Postgres source and its comments remain the documentation.

```blood
namespace pgapi

/// Release with `table_close`. Does not check privileges.
pub linear struct Relation { priv p: u64, priv lockmode: i32, priv lease: pgood.Anchor }

pub service access_table {
    fn table_open(relationId: pgsys.Oid, lockmode: i32) -> Relation fails { pgood.Error };
    fn table_close(move relation: Relation);
    fn relation_ref(relation: Relation) -> pgood.Ref<pgsys.RelationData> from { relation };
}
```

```blood
fn natts(rel: pgsys.Oid) -> i32 needs { pgapi.access_table, pgood.Peek } fails { pgood.Error } {
    let r = pgapi.access_table.table_open(rel, 1)?
    defer pgapi.access_table.table_close(move r)
    pgapi.RelationData.rd_refcnt(r.get())
}
```

- `table_close` takes no lock mode: `with = ["lockmode"]` made the handle remember it. Closing while keeping the lock is `table_close_keep_lock`, generated because the rule lists `0` as a meaningful value.
- Opening functions for relations are generic over the lock mode (3.3). The listing shows the shape that F7 ran, before that was added.
- **Header moves.** A service is named after the header that declares the function in the newest supported major. 96 functions have moved at least once (P5). In an older major the function still appears under the newest name, so author code does not change.
- **A function missing in some majors** is missing from that major's service. Author code gates it with `@pg.only`, and the build error in the other majors names the range from the index.
- **A signature that changed** follows each major by default. A rule may give one shape for all, where an added argument has a value that means "as before", with evidence.
- `Mem`-class parameters: a function with an `allocated` result gains a leading `cx: pgood.Context`.
- The layer that implements a service needs `std.Unsafe` and `pgsys`'s shim service. Authors never see either.

### 5.2 Field access

`Ref<T>` is a pointer with a lender. One accessor per field, in a namespace named after the struct:

```blood
namespace pgapi.Query
pub fn commandType(r: pgood.Ref<pgsys.Query>) -> pgsys.CmdType needs { pgood.Peek }
```

CHECKED and run as a test (F7). `pgood.Peek` is a small service of typed loads. `Ref<T>`, `Anchor` and `Peek` are in `pgood` (00, sections 4.4 and 5.1). A pointer field returns `Option<Ref<U>> from { r }` unless a rule says it is never null. An embedded struct returns a `Ref` into it. A `List *` returns `pgood.ListRef<T>` when a rule gives the element type, which for node trees comes from the comments that `gen_node_support.pl` also relies on, reviewed. Writing a field is raw.

Bitfields and flexible arrays use 01's C accessors.

### 5.3 Structs that own

A `linear` handle is generated for each type that some `owned` rule returns. If two functions return the same C type with different release functions (`table_open`, `index_open`), there are two handle types, and both lend `Ref<pgsys.RelationData>`.

### 5.4 Hooks

For every hook variable, from the function-pointer type:

```blood
@derive(Copy) pub struct ExecutorStart { pub queryDesc: pgood.Ref<pgsys.QueryDesc>, pub eflags: i32 }
pub struct ExecutorStartPrev { priv f: u64 }
pub fn ExecutorStartPrev.call(move p: ExecutorStartPrev, a: ExecutorStart) needs { chain } fails { pgood.Error }
```

- The name is the variable without `_hook`. `planner_hook` gives `pgapi.planner` and `pgapi.plannerPrev`.
- `Prev` is used once, because `call` takes it by `move`.
- Each parameter carries the vocabulary of 3.3. A pointer borrowed for the call cannot be stored outside it (F7).
- The chain calls the previous hook if there was one, else the function in `standard`, such as `standard_ExecutorStart`. A hook with `standard = "none"` does nothing in that case.
- The rule also gives the entry kind, and the few hooks that cannot use the normal wrapper: `emit_log_hook` is `error_in_flight` (02, section 8.1).

The C side, one wrapper and one saved pointer per hook an extension uses, is emitted by 04. Modes such as `before`, `after` and `depth()` are 05's.

### 5.5 Callback tables

```blood
@pg.callbacks(FdwRoutine, name: "places_fdw")
pub struct Places { at: u64, names: Vec<str> }

pub fn Places.BeginForeignScan(cx: pgood.Context, node: pgood.Ref<pgsys.ForeignScanState>, eflags: i32) -> Places ..
pub fn Places.IterateForeignScan(mut s: Places, node: pgood.Ref<pgsys.ForeignScanState>, mut out: pgood.SlotWriter) -> bool ..
```

- **Companions are named after C members.** A member whose rule says it uses state takes `mut s` first; the one that `creates` state returns it; planner-side members take no state.
- **Coverage is every such struct in the headers.** 15 has about 20 and 19 about 25, and they include `FdwRoutine`, `IndexAmRoutine`, `TableAmRoutine`, `TsmRoutine`, the three custom-scan tables, `OutputPluginCallbacks`, `ExtensibleNodeMethods`, `RmgrData` and, in 19, `CopyToRoutine` and `CopyFromRoutine`. Several are internal and get `raw` or `omit` with the reason.
- The annotation can only be used for a table whose verdict is `wrapped`. For `raw` ones the author builds the struct in C layout with `@pg.callback` functions (05, section 13).
- Data members of the struct, such as `amstrategies`, are arguments of the annotation or a companion `Places.config() -> pgapi.IndexAmConfig`, a generated struct of the non-pointer members.
- Missing required members, a misspelled companion, and a wrong signature are errors at the author's line. A member that this major lacks is an error that names the range, unless gated.
- 04 emits the C wrappers, the filled-in struct and the handler function. State is `Held` in 02's `Bound`.

A row-producing member has a parameter that C does not: `SlotWriter`, from the rule `slot = "ss_ScanTupleSlot"`. The rule says which slot to fill; `pgood` does the filling.

### 5.6 Globals, constants, macros

Globals follow a rule with `reads` and `writes`: most are readable through a generated function in the header's service, volatile ones through a C accessor (01). Writing any global is raw. Constants need no verdict of their own: they have no contract, and a class rule covers them. Macros with a signature in `macros.toml` are functions of their header's service.

### 5.7 The entry table

`rules/entries.toml` gives, for each kind of entry, the wrapper and the services that exist there. Glue provides exactly those (00, section 5.1).

| Entry kind | Wrapper | Groups |
|---|---|---|
| `sql_function`, `trigger`, `executor`, `planner`, `utility` | normal | all |
| `parse` | normal | all |
| `callback_scan`, `callback_plan`, `callback_am`, `pre_commit` | normal | all |
| `decode` | normal | `anytime`, `session`, catalog reads |
| `authentication` | normal | `anytime` |
| `init` | normal | `anytime`, settings |
| `worker` | normal | `anytime`; `session` after connecting; `transaction` inside `pgood.transaction` |
| `xact_event` (other than `pre_commit`), `invalidation`, `exit`, `context_reset` | no-throw | `callback_safe`; never a release of something a resource owner holds |
| `redo` | normal, but an error ends recovery | page access only (05, section 9) |
| `error_in_flight` | 02, section 8.1 | none, or `callback_safe` for `finally` |

05 section 2.2 describes the same table for readers. This one is what the tool uses, and 05's is checked against it in CI.

## 6. What the generated types must reject

F7 compiled one right program and these eight wrong ones. Each is a test for every generated shape of its kind, in 00's rejection suite (AR-9).

| # | Wrong program | Rejected with |
|---|---|---|
| 1 | Read a relation's descriptor after `table_close` | `live_view` |
| 2 | Open a relation and never close it | `linear_not_consumed` |
| 3 | Return a pointer borrowed from a relation that the function closes | `live_view` |
| 4 | Call the previous hook twice | `use_after_move` |
| 5 | Use a service that the entry does not provide | `service_wiring` |
| 6 | Use a nullable result as if it were not null | `type_mismatch` |
| 7 | Make a `Ref` from an integer without `std.Unsafe` | `service_wiring` |
| 8 | Keep a hook's argument in a `Vec` that outlives the call | `convention_mismatch` |

The rules of section 8 add these. The programs are checked against signatures only, in [`probes/rules/misuse/types`](../../probes/rules/misuse/types/), each beside an accepted one:

| # | Wrong program | Rejected with |
|---|---|---|
| 9 | Use the row of `index_getnext_slot` without testing that there is one, or without asking whether it needs a recheck | `type_mismatch` |
| 10 | Use the previous row after the next call | `live_view` |
| 11 | Call `index_fetch_heap` without a TID, with an earlier one, or twice for one | `type_mismatch`, `live_view`, `use_after_move` |
| 12 | Begin a bitmap scan with `SnapshotSelf`, or fetch rows from one | `type_mismatch` |
| 13 | Insert into an index opened with `AccessShare` | `trait_impl` |
| 14 | Close an index before its `IndexInfo`, or forget the cleanup | `live_view`, `linear_not_consumed` |
| 15 | Free an `EState` before the `IndexInfo` that caches expressions in it | `live_view` |
| 16 | Flush a relation under a weaker lock than `AccessExclusive`, or while one of its buffers is pinned | `type_mismatch`, `live_view` |
| 17 | Read the LSN of a page that is only pinned, or mark a page dirty under a share lock | `type_mismatch` |
| 18 | Lock a page twice through one pin, or release a pin while its page is locked | `live_view` |

The limits are those of 00 section 4.3: these are catches by an incomplete checker, not proofs. Section 8.2 lists what they miss.

## 7. Coverage and reports

`pgood dev rules status`, a command of the repository and not of the shipped tool, prints for each major:

```text
pg18   functions 9,884   wrapped 0   raw 0   omit 0   unreviewed 9,884   stale 0
       structs   1,495   ...
       hooks        33   ...
       tables       23   members 0 / 0
```

(Counts are illustrative until RULES-W2 exists.)

- Every extension build reports unreviewed items **that the extension uses**, and `pgood info` gives the totals.
- PGOOD's CI prints the totals on every change, forbids them to rise, and from M6 requires zero unreviewed and zero stale. No release happens before that (R14).
- For a user's own headers, a fork, or a minor newer than the rules, items without a verdict exist only in `pgsys`, and the build says which. The user can add a rules file in the project through `[bindings]` in `pgood.toml` (01, section 9). Items it covers appear in `pgapi`.
- **A stale rule does not break a user's build.** A new minor can change a function's body without changing its contract. The build notes it; CI blocks our release, not theirs.

## 8. How the rest gets written

For what inference leaves open.

Nobody writes 10,000 rules by hand, and nobody should trust 10,000 rules that no one checked. The work is divided by who is good at what:

1. **The analyzer** produces facts for every item.
2. **Class rules** are written first. They should cover most of the surface.
3. **AI agents draft the remaining items**, a header at a time, with the function's source, its callers and its facts at hand. A draft must cite evidence, and may answer `raw`.
4. **The tool checks** every draft: the cited symbol exists in every major in range; no fact contradicts it; the release function takes the right type; the generated code compiles in all five majors. **A parameter that only some majors have needs its own claim**, or the draft is rejected.
5. **A second agent, given the rule and the source but not the first one's reasoning**, tries to refute it. It also gets the differences between the function's bodies in the five majors, and works through a list: relation kinds without a table access method, row type against descriptor, new parameters, lock modes, and the state left after a "false" or NULL result. Headers that handle scans, slots, buffers or pages get **two refuters who do not see each other's work**. A rule with one confirmed error is read again as a whole, by someone who did not refute it. **A disagreement, or a question the function's source does not settle, goes to an agent that studies every caller in core and contrib** and decides from how Postgres uses the function. In doubt it picks the narrower type, or documents the condition. Each batch has planted errors, and is redone if one is missed; finding them all proves little (9.1).
6. **A reviewing agent that took no part in the batch** checks class rules, all `nothrow` rules without a proof, all rules that overrule a fact, and a random sample of each batch. The maintainer is asked about goals and trade-offs, not about Postgres internals that can be looked up. If the sample shows more than one error in fifty, the batch is redone. The sample is drawn from rules nobody disputed, because drafters share mistakes.
7. **Generated tests** exercise what can be exercised: call with a missing object, call inside a failing transaction, leak checks after success and failure, on assert builds.

`reviewed` records who did which of these. The order of work follows value: what `pgood` itself uses, then hooks and callback tables, then the headers pgrx extensions include most, then the rest. The order does not change the finish line.

### 8.1 Rules for drafters

Decided by reading every caller in core and contrib of five majors, and by C tests. A refuter checks a draft against the same list. None of them asks for a check at run time.

| # | Rule | Learned from |
|---|---|---|
| 1 | The signature follows what Postgres's callers do. If none of them does something, it is not in the wrapper, even if a comment seems to allow it. | `ReadBufferExtended` with a zeroing mode; `ReleaseBuffer` in an abort callback |
| 2 | An output can be read only when the status says so, and a flag that qualifies it is part of its type. | `index_getnext_slot` and `xs_recheck` |
| 3 | If two arguments must belong together, take one; the handle remembers the other. | `index_insert`: one `IndexInfo` used for two indexes put the entry into the wrong one |
| 4 | A struct that caches something borrows whatever filled the cache. Look for members named `*Cache` or `*State` and for `void *`. | `BuildIndexInfo`; `FormIndexDatum` and its `EState` |
| 5 | An argument that changes who owns or locks the result is fixed, or the function is split. | `ReadBufferExtended` with `RBM_ZERO_AND_LOCK` |
| 6 | A new flags argument is fixed at the value that means "as before". If a flag is wanted later, it becomes a named `bool`. | `MakeTupleTableSlot` in 19 |
| 7 | "The caller holds lock X" is the type of an argument: the guard of X, or a relation opened in that mode. | `BufferGetLSNAtomic`, `FlushRelationBuffers` |
| 8 | A result that only some calls yield gets its own type, returned by those calls. | the snapshot of `index_beginscan_bitmap` |
| 9 | A condition that no type carries is one sentence in `documents`. Look for it in each `Assert` and each "should" or "must" of a comment. | catalog reads under a buffer lock |
| 10 | `callback_safe` needs a caller in core that calls it from such a callback, or a function that touches no resource owner, lock, catalog or memory allocation. So nothing that a resource owner releases is offered there. | `ReleaseBuffer`, `UnlockReleaseBuffer` |
| 11 | `nothrow` needs every path to be FATAL, PANIC or an assertion, whatever arguments a caller passes. | `MarkBufferDirty`: an ERROR for buffer 0, so it is guarded |
| 12 | If majors differ, one signature is right for all of them: the one the strictest needs. | `MarkBufferDirtyHint`: a share lock is enough before 19 |

FATAL and PANIC never jump, so no guard would catch them (RAN on five majors, with an ERROR raised while each was reported).

### 8.2 What the types do not catch

These compile. Each is a sentence in the documentation of the functions it names. "RAN" means that a C program showed it on 15.19 to 19rc1 with assertions, on macOS.

| Misuse | What happens | Why no type |
|---|---|---|
| Lock a page of a table exclusively, then scan the table | RAN: 15 to 18 hang, and `statement_timeout` does not end it. 19rc1 fails an assertion | The scan and the page both borrow the relation, and neither knows the other |
| Lock one page through two pins | the backend waits for itself. In C, an unlock through either pin releases the only lock | Blood sees two pins, not one page (checked: it compiles) |
| Lock a system catalog's page exclusively, then do anything that reads a catalog | RAN: assertion. Without assertions the backend waits for itself (`AssertBufferLocksPermitCatalogRead` in `bufmgr.c`) | Which relation it is is known only at run time |
| Hold an LWLock or page lock across `subxact` or SPI | an aborted subtransaction releases every LWLock, so the guard protects nothing (VERIFIED, `AbortSubTransaction`) | A closure may use every service of the function around it, so "no SPI in here" cannot be said |
| Advance a scan inside a `subxact` that began after it | Postgres raises an ERROR if the scan has to move to another page | The closure may use outer values |
| Pass `InvalidBlockNumber` to `ReadBufferExtended` | RAN: it adds a block to the relation. `Storage.extend` is the operation for that | A block number is any `u32` |
| Read the active snapshot, user ID or a setting between a caught error and its abort | the failed code's value (02) | State of the backend, not of a value |
| Values, TID and row type that do not match the relation | wrong index entries or misread columns | Known only at run time |

### 8.3 A new major

Adding a major: run 01 and the analyzer over it, extend ranges for everything unchanged, and review what is new or stale. From P5, 145 to 432 declarations change with each major. Bodies change more often than declarations; the number has not been measured (RULES-P5).

## 9. Probes

Done: F7 (shape), F8 (scale), F9 (analysis), and P2 on 18.6: about 190 sampled functions, judged by hand from their `return` and allocation lines; kept "allocates always" and "may return NULL", with the limits in section 4. P3 is answered in 9.1: the target was not met. **P7: do these misuses do damage without an error, and can types refuse them? Yes, and mostly (section 6, rows 9 to 18).** Four C programs in [`probes/rules/misuse`](../../probes/rules/misuse/) return a row that never existed, fetch `k=99` for `k=10`, put an index entry into the wrong index, and empty a page of a table under `AccessShareLock`. Each has the correct use as its control. The C programs RAN on 15 to 19, on macOS with assertions and on Linux x86-64 without. Open, with P3 kept for its repeat in RULES-W9:

| ID | Question | Smallest program | Expected | Fallback |
|---|---|---|---|---|
| RULES-P1 | How much of 18.6 do class rules and facts cover before anyone writes an item rule? | 20 class rules over the 18.6 model | over 70% of functions | more drafting by agents; the finish line stays |
| RULES-P3 | How often is an agent's draft wrong? | 5 headers of different kinds, about 200 functions, drafted twice, refuted, and judged from the source | under 2% wrong after refutation. **RAN: 11.3% before, 3.1% after** (9.1) | taken: a stricter workflow (section 8) and more `raw` for scans, slots and buffers |
| RULES-P8 | How much of each function's contract can be inferred, and how often is it right? | extend the analyzer; compare with the settled rules, the judged drafts of P3 and a fresh sample | precision for each kind of fact; the share of functions with nothing left open | rules and agents for that kind of fact |
| RULES-P4 | Does the shape hold against the real server? | `access_table`, `lsyscache`, `ExecutorStart` and a five-member FDW, generated from rules, on five majors with assertions | F7's results, no leak warnings | fix the shape before writing more rules |
| RULES-P5 | How many cited definitions change between two minors and between two majors? | hash every function body in 18.x and 19 | under 15% per major | hash the control-flow facts instead of the text |
| RULES-P6 | Does a callback table with every member present compile, and how large is it? | `TableAmRoutine` with stub companions on 15 and 19 | builds; only used wrappers are linked | emit wrappers only for companions that exist |

P4 comes next. P3 missed its target by a little overall and by a lot for one kind of claim, so R14 stays possible but needs more checking than planned.

### 9.1 RULES-P3: how often a drafted rule is wrong

**RAN once, by hand, in M0.** The tools of RULES-W1 and W2 do not exist yet. One AI agent judged the truth, not the maintainer.

**Method.** `access/genam.h` (40 functions), `executor/tuptable.h` (32), `utils/resowner.h` (17), `storage/bufmgr.h` (68) and every second function of `utils/lsyscache.h` (62) in 18.6: 219 functions, chosen before drafting, plus 14 structs, callback tables and hooks. Two agents drafted all of them separately, with the analyzer's facts for five majors and the source of 15.19, 16.15, 17.11, 18.6 and 19rc1. Four other agents each tried to refute half of one draft, without its reasoning; five errors were planted in each half. The judge then read the 18.6 body of every wrapped function and compared the bodies in the other majors. "After" counts a rule as wrong if at least one of its errors was not reported, and assumes that every reported error is then fixed correctly.

The drafters used section 3 plus trial keys for preconditions and for by-value results that mean "none".

| Claim | Wrong before | After refutation (95% interval) |
|---|---|---|
| Ownership and release | 0 of 227 | 0 (0 to 1.6%) |
| Nullability, including "none" values and outputs | 4 of 295, 1.4% | 0 (0 to 1.2%) |
| Lifetime and borrowing | 5 of 227, 2.2% | 2, 0.9% (0.1 to 3.1%) |
| Can throw, `nothrow` | 0 of 319 | 0 (0 to 1.1%) |
| `requires` | 0 of 319 | 0 (0 to 1.1%) |
| Preconditions: locks, flags, relation kind, row type | 31 of 319, 9.7% | 8, 2.5% (1.1 to 4.9%) |
| **Rules with any error** | **36 of 319, 11.3%** (8.0 to 15.3%) | **10, 3.1%** (1.5 to 5.7%) |
| Of those, could corrupt or crash memory | 23, 7.2% | 7, 2.2% (0.9 to 4.5%) |

Each draft of a function counts once, so 319 is 156 plus 163 wrapped rules, not 319 independent functions; the true intervals are wider. The drafts differ: 9.6% and 12.9% wrong before, 5.8% and 0.6% after. `raw` was the answer for 27% and 23% of functions.

- **The mechanical checks changed no number after refutation.** Comparing parameter lists found the missing `flags` of 19 in 7 rules, all of which the refuters had also reported. Comparing `nothrow` with "can throw" gave 9 alarms, all false. Whether generated code compiles could not be checked.
- **Agreement is not truth.** 12 errors were in both drafts. The drafters said "high confidence" for 25 of the 36 wrong rules.
- **Refuters vary more than drafters.** On the scan and slot headers one reported 6 of 13 errors, another 16 of 17. Both found all their planted errors, 20 of 20 over the four, so planted errors measure attention and not skill. No refutation was clearly false.
- **The kind of header decides.** `lsyscache.h`: 2 of 123 rules wrong. `genam.h`, `tuptable.h` and `bufmgr.h`: 34 of 192.
- **Typical errors:** a slot that must not be read after `index_getnext_slot` returns false; a view or partitioned table where the code needs a table access method; a tuple whose row type does not match the slot; what 19 newly demands (`TupleDescFinalize`, `flags`, share-exclusive locks).

**Limits.** All agents and the judge are the same family of model, so a mistake they all make is invisible here. The judge had seen the refuters' summaries, and did not read every function called at depth. The rates after refutation are therefore lower bounds. The five headers are harder than the average header.

**Cost.** 1.5 million tokens for both drafts and four refuters, or about 3,300 tokens for each item drafted and refuted once. For 10,000 items that is about 33 million tokens and 14 hours of agent time, before class rules reduce it and before a second refuter and people add to it. This is a straight-line estimate from one run.

**What it changed.** The run showed what section 3 could not say: preconditions, the state after a false result, "none" values, ownership through outputs, and locks held on return. Section 3 now has types or keys for these, says that they are `raw`, or has them documented. The questions the refuters left open were settled from Postgres's callers, which gave the rules in 8.1.

## 10. Work items

| ID | Work | Depends on | Accepted when |
|---|---|---|---|
| RULES-W1 | Rule format, loader, precedence, error messages | BINDINGS-W4 | the examples here load; each documented mistake has a test; each narrower type of 3.3 is generated |
| RULES-W2 | Verdict accounting, evidence hashes, stale detection, `status` | RULES-W1, BINDINGS-W10 | every item of five majors is listed once; editing a cited function in a copy of the source reopens its rule |
| RULES-W3 | Analyzer: call graph and "can throw", then the other facts. **Done** on macOS and on Linux x86-64, five majors each | none | F9 corrected and repeated for five majors with every skipped file explained; a planted throw is found |
| RULES-W4 | Class rules, and `builtin` through `pg_proc.dat` | RULES-W1, RULES-W3, TYPES-W3 | P1 measured; ten built-in functions of different types agree with SQL |
| RULES-W5 | Emit services, owned handles, `Ref` accessors | RULES-W1, BINDINGS-W6, RUNTIME-W5 | P4's function part; section 6 rows 1 to 3, 6 to 8 and 9 to 18 |
| RULES-W6 | Emit hooks and chain | RULES-W5, CODEGEN-W5 | P4's hook part; every hook of five majors compiles; section 6 row 4 |
| RULES-W7 | Emit callback tables, configs, state placement | RULES-W5, RUNTIME-W7 | P4's FDW part, P6; a missing required member is reported at the author's struct |
| RULES-W8 | Entry table and its check against 05 | RULES-W1 | section 6 row 5 for every entry kind |
| RULES-W9 | Drafting and refutation workflow, sampling | RULES-W2, RULES-W3 | P3, first measured by hand in M0, repeated through the tools with the same or better result |
| RULES-W10 | The rules themselves, all majors | RULES-W4, RULES-W7, RULES-W8, RULES-W9 | zero unreviewed, zero stale |
| RULES-W11 | Generated contract tests | RULES-W5, TOOLING-11 | runs for each `wrapped` function whose arguments can be made; the leak check is clean |
| RULES-W13 | Infer contracts: ownership pairs, borrows, NULL results, required context, held locks. Proved facts and habits of callers are kept apart, each with a measured precision | RULES-W3 | P8 repeated on five majors; a header generated from inferred facts alone compiles and refuses the misuses of section 6 that it covers |
| RULES-W12 | Reference documentation from rules, with evidence links | RULES-W10 | every `pgapi` item says what it owns, needs and does not check |

## 11. Costs measured

| | Result (F8, 18.6 signatures, 484 services, 7,365 operations) |
|---|---|
| `pgapi` source | 2.9 MB |
| `blood check pgapi` | 2.3 to 2.8 s, 975 MB of memory |
| Release build of an extension using one operation | 1.4 s cold, 0.10 s unchanged, 0.25 s after an edit |
| Store size | 127 MB |
| In the finished library | one shim symbol |

The synthetic P5 package took 5.1 s to rebuild because the edit was in the same file. With `pgapi` as its own package, an author's edit does not rebuild it.

Struct accessors, callback tables and documentation comments were not in that measurement. TOOLING-P9 covers the full set.

## 12. Risks

| Risk | Response |
|---|---|
| A wrong rule makes a wrapper that lies | Measured: 3.1% of rules after one refuter, nearly all missing preconditions (9.1), which now become types or documentation. Facts veto; careful defaults; two refuters for scans, slots and buffers; sampling; contract tests. The documentation shows the evidence and says that its list of conditions may be incomplete |
| R14 is a large amount of review | Class rules first, P1 measured early, `raw` always available. P3 puts drafting at tens of millions of tokens; the reading by people is the larger cost and is not measured |
| Agents produce plausible but wrong evidence | The tool checks that each symbol exists; a second agent works without the first one's argument. Two agents can share a mistake, so agreement is also sampled |
| The service list in a signature grows long | Authors declare bundles; helpers in one file usually share a header |
| Postgres's contracts live in comments that are wrong or missing | Source beats comments; when neither settles it, `raw` |
| 975 MB to check `pgapi` is too much for small CI machines | Emit only the headers a project uses, found by `tool/source` from the author's code (TOOLING-P9's fallback) |

## 13. Rejected alternatives

| Alternative | Why not |
|---|---|
| Hand-written safe API over `pgsys`, as pgrx | R13. Also covers a popular subset only, which R14 rules out. |
| Raw bindings plus documentation | Leaves ownership, nullability and errors to every author. |
| Generate everything as `Option` and guarded, no rules | Honest about null and errors, silent about ownership, lifetimes and state, which cause most bugs. It is the default when nothing is known. |
| Annotate Postgres's headers | We do not own them, and authors build against installed copies. |
| One service per subsystem, or `Read` and `Write` | R11. Someone would have to assign and maintain it. The header is a division that Postgres maintains. |
| Rules as Blood code | Could not be checked, counted or rewritten without compiling. |
