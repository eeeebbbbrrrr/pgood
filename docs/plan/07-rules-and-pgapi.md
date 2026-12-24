# 07. Rules and pgapi

How Aorta learns the contracts of Postgres's internal API and generates Blood that states them, so that the compiler refuses misuse. It owns R11, R13 and R14, and serves R4 and R8. It defines what a tool infers, the file of answers for the rest, and the shape of the generated `pgapi`.

[01-bindings.md](01-bindings.md) reads headers and emits `pgsys`. This document takes the same model, adds the contracts, and emits `pgapi`. [02](02-runtime-safety.md) owns the wrappers and `Held`; [05](05-postgres-api.md) owns the hand-written parts of the server API.

**Evidence.** Blood 0.0.19; Postgres 15.19, 16.15, 17.11, 18.6 and 19rc1, and the contracts also hold on 15.20, 16.16, 17.12, 18.7 and 19.0 (8.4). **RAN**: compiled and executed, or for a tool, run over real source, on macOS arm64. **CHECKED**: accepted or rejected by `blood check`. **VERIFIED**: read at the symbol cited. **ASSUMED**: has a probe in section 9. F7 to F9 are in [PROBES.md](PROBES.md).

## 1. The problem and the answer

A C prototype says `Relation table_open(Oid relationId, LOCKMODE lockmode)`. It does not say that the result must be closed with `table_close`, that it is never null, that the call needs a transaction, that it can raise an error, or that it checks no privileges.

The headers do not hold these facts, but the **source** does: in the function, in its assertions, and in what every caller in core and contrib does with it. So the order of work is:

1. **Infer.** `tool/analyze` reads each function and all its callers in five majors, and states what must be true (section 4).
2. **Emit.** The generator turns that into Blood types, which refuse misuse at compile time (section 5).
3. **Decide the rest.** Where inference says "open", a person or an agent reads the C code and writes an answer, as data (sections 2.4 and 8). A function without an answer is left out of `pgapi` and stays in `pgsys`.

The headers of 18.6 declare 8,086 functions that are not SQL-callable (RAN; RULES-P8):

| | 18.6 | 15.19 to 19rc1 |
|---|---|---|
| Nothing left open | 6,900, 85% | 83 to 85% |
| Also without a guess on the strict side | 4,358, 54% | 54 to 55% |
| Left open for section 8 | 1,186 | 1,132 to 1,264 |

The other functions in the headers, about 2,000 to 3,000 a major, are SQL-callable, and are called by their SQL names. The five majors share most of the surface: 8,748 functions exist in all five, and 89% of those have the same declaration in each (P5).

**A complete signature is not a complete contract.** The analyzer is silent about what it does not find, and section 4.3 measures how often. A wrong type that refuses good code or accepts bad code is worse than a gap, so thin evidence means "open".

## 2. Rule files

```text
rules/
  core.txt                  the macros that the runtime needs, and its functions without a guard (01, section 7)
  contracts.jsonl           what the analyzer found out, for all majors (2.3): generated, committed, never edited
  reviewed.jsonl            answers to what it leaves open (2.4): written by people and agents
  instead.txt               what to write in place of a macro that is not bound; `aorta show` prints it
  since.txt                 what each minor release added to the server's symbols: from `tool/linux/since`, a line for each minor
```

They are data, not Blood: nobody compiles them, and a tool can check, rewrite and count them. The first plan had TOML files with a rule for each item, rules for classes of items, and tables of hooks and entries. Inference took their place.

### 2.1 What becomes of a function

`typed.txt` beside the bindings (01, section 9) counts them for each major:

| | Meaning |
|---|---|
| full | In `pgapi`, and nothing is open |
| partial | In `pgapi`, with a line `OPEN` in its comment for what is not known |
| left out | Only in `pgsys`, with the reason |

Everything in `pgapi` is in `pgsys` too, so R4 holds. What cannot work from an extension is in neither, and `report.txt` says why: `va_list`, variadic functions, symbols that the server does not have.

**`raw` is a respectable answer** (2.4). A wrapper that lies is worse than none. The reason says why the types of section 3 cannot describe its use, for example "returns a pointer into a buffer whose pin the caller must track". Being risky is not a reason.

### 2.2 Evidence

An answer cites the C files and symbols that were read, and names the C type of its function. If a new major changes the type, the answer stops counting, and the function is open again. **A body that changes under the same type is not noticed**; the analyzer prints where inference and an answer disagree, which finds some of those.

### 2.3 The contracts file

`rules/contracts.jsonl` holds what the analyzer found out, for all five majors. `tool/analyze` writes it and `tool/bindgen` reads it, both through `tool/rules`. It has names and signatures from Postgres and nothing else of its source. One JSON object a line, always in the same order:

1. **The header**: `format`, now 1; `read`, the versions whose source was read; `modes`, the relation lock modes with their numbers. A reader refuses a format that it does not know.
2. **Functions**, by name. `majors` says for which majors the line holds. A function whose contract differs between majors has one line for each contract. `since` and `until` name a minor that an extension needs, or must not have, if it calls the function (8.4).
3. **Callbacks**: hook variables, function pointers in structs, and parameters that are functions, in the same way.

```json
{"majors":[17,18,19],"function":"heap_copytuple","header":"access/htup_details.h","c_type":"HeapTuple (HeapTuple)",
 "result":"allocated","result_grade":"proved","null":"maybe","null_grade":"proved","state":"anytime","state_grade":"shown",
 "throws":"indirect","params":[{"name":"tuple","null":"maybe","null_grade":"shown"}]}
```

- Every key and its values are documented where they are defined, at `Claim`, `ParamClaim`, `CallbackClaim` and `ArgumentClaim` in [`tool/rules/src/contract.blood`](../../tool/rules/src/contract.blood). An empty value is left out.
- `open` lists what is not known. A function with a question about NULL, or about what its result is part of is left out of `pgapi`, and the end of `pgapi.blood` lists it with the reason: nothing unknown is passed as NULL without a word. Four kinds of question do not leave it out, since the types can take the closest form and the comment has an `OPEN` line:
  - How long an argument is kept. `Lasting<X>` then asks for one that lasts as long as the process. If the function also changes the argument, it takes it as it is, and the line says that a pointer to it stays behind.
  - What one argument keeps of another, if no loan can say it (3.3), as `CopyFrom` keeps memory of the current context in its `cstate`.
  - What it ends or locks, if no type says whose that is, as `SPI_cursor_close` ends a cursor that comes back as a bare address. The form leaves it out, and the line says what the caller must see to.
  - A doubt, which starts with "nobody has read" (`rules.DOUBT`): the analysis found a contract, and also a sign that it may be too lax.

  `notes` lists what is not known but does no harm.
- **What `pgapi` offers does not go away in silence.** [`names.txt`](../../tool/bindgen/tests/names.txt) has every function and every service of `pgapi` with its majors, as of the last commit, and a test of `tool/bindgen/tests` lists what is gone and what is new. `WRITE_NAMES=1` brings the list up to date, so a name that goes is a line in the diff. Only a contract that is known to be false is a reason for one to go.
- Reading five majors and holding every claim against every call (`--check`) took 185 s and 2.9 GB, and without the check 225 s on a busy machine (RAN, macOS arm64). It is 5 MB.

### 2.4 The file of answers

`rules/reviewed.jsonl` holds what people and agents answered to the questions in `open`. It is a file of its own, so a new analysis never loses an answer. Nothing joins the two on disk: `bindgen` reads both and joins them ([`reviewed.blood`](../../tool/rules/src/reviewed.blood)).

```json
{"function":"make_thing","majors":[17,18],"c_type":"Thing *(char *, MemoryContext)",
 "set":{"result":"borrowed","from":["cxt"],"kept":{"name":["session"]}},
 "documents":["One short sentence that no type says."],"evidence":[{"file":"src/backend/..","symbol":"make_thing"}]}
```

- **An answer with `whole` replaces everything that was inferred about its function**. About locks and what a call begins, what was inferred stays unless the answer says something. Its words there are those of the contracts: `needs`, `locks`, `switches`, `begins`, `ended_by`, `finishes`, `during`, `after_error` and `if_it_fails`. Someone read the C code and all callers for it. The functions that extensions use most have such answers. The analysis with `--reviewed` prints where inference says something else; that count tells what to repair in the analyzer.
- **Of the other answers, what is inferred beats what is reviewed.** Such an answer fills only what is open, for its majors, and only while `c_type` is the signature that was read.
- An answer against a proved claim is a mistake: a test of `tool/rules` fails, and no bindings are made. A line with `disputes` overrules the claim and says why. It is meant to be short-lived, until the analyzer is right.
- **`raw` stays in `pgapi`**, since a function that everybody uses must not be missing: it needs `pgsys.Raw`, gives bare addresses, and its comment has the reason. All else that is known holds: NULL, names, errors, the transaction.
- `bare` is the same for the result only.
- `"ends":{"tuple":"alone"}` says that a function does to its argument what the usual end of such memory does, and no more, as `SPI_freetuple` is `heap_freetuple`. Both then take the same type by `move`. With `"yes"` they do not, since `list_free_deep` frees more than `list_free`.
- `"kept":{"(the context)":["str"]}` says that `str` points into the current memory context from now on, as after `initStringInfo(str)`.
- An unknown name or word in an answer stops the import.
- **One source has to compile with every major.** So where the C type of a function is the same in several majors, they all get the strictest of what was found in any of them ([`alike.blood`](../../tool/rules/src/alike.blood)). They differ only if two lines here, both with `whole`, answer for different majors, because Postgres changed what the function does. A question that is open in one major is open in all, except where one major just showed nothing: then the comment says what the others show. The names of types come from all majors too. A test of `tool/bindgen/tests` compares the majors that are set up.
- `documents` become the comment above the function. The comment also says whether the contract was read from the C code or inferred.
- `"kept":["session"]` makes the parameter a `pgapi.Lasting<T>`, which only `pgapi.lasting(x)` gives, with `pgsys.Raw`: the word of the caller that `x` lasts as long as the backend.
- `analyze.out -o rules/contracts.jsonl --reviewed rules/reviewed.jsonl` says which answers inference has settled since, in the same way or in another, and which questions are still open. An answer that is settled can go.

## 3. Vocabulary

A contract can say only these things. The keys below are those of the design; the files write them as [`contract.blood`](../../tool/rules/src/contract.blood) documents, and the types are `view T` where the tables say `Ref<T>`. **A misuse is met in one of two ways: a type or signature that makes it fail to compile, or a sentence of documentation.** Aorta adds no check at run time that Postgres does not make itself ([REQUIREMENTS.md](REQUIREMENTS.md)).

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

- **After false or NULL there is nothing to read.** Outputs, and a row lent by a slot, exist only inside the `Option`. After `index_getnext_slot` returns false, the C slot holds a row that never existed (RAN, [`probes/rules/misuse`](https://github.com/eeeebbbbrrrr/aorta/tree/0493fb3abe7b674d8828195c834abd7abfedaf26/probes/rules/misuse)); no Blood value leads to it.
- **A flag that says how to read the result becomes part of its type.** `index_getnext_slot` returns `.Exact(row)` or `.Recheck(row)`, from `status = "scan->xs_recheck"`, so an author has to say what happens in the second case.
- **An owned object may arrive through an output parameter.** A parameter with `out = true` takes the keys of this table.
- **Ownership that depends on another output**, such as `shouldFree` of `ExecFetchSlotHeapTuple`, is `raw`. So is a function that returns a pin and a lock together. `aorta` offers the pin and the lock as two handles, and the second borrows the first (05, section 8).

### 3.2 Wrapper class

02 defines the classes and 01 emits the shims.

| `wrapper` | Use | Needs |
|---|---|---|
| `guarded` | the default | nothing |
| `nothrow` | cannot reach an error on any path, allocation included | a line in `core.txt`; only for the runtime |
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
| `nullable = true` | NULL is allowed and means something | `Option<Ref<T>>` |
| `out = true` | written by the callee | becomes part of the result tuple |
| `len = "param"` | pointer and length pair | `[T]` or `[u8]` |
| `changes = true` | this call may free, move or overwrite what an earlier result points at that came from this argument | `mut` and `Exclusive<T>`, so the checker rejects the earlier result |
| `text = true` | a C string | `str`, converted once |

`majors` limits one parameter too, for those that only some majors have: `flags = { fixed = "0", majors = "19" }`.

**`changes` is how scans work.** `systable_getnext` overwrites or frees the row that it returned before:

```blood
let s = pgapi.Transaction.systable_beginscan(r.rel(), oid, true, .None, 0, .None, cx)?
defer pgapi.Transaction.systable_endscan(move s)
while pgapi.Transaction.systable_getnext(mut s.sysscan, cx)? is .Some(row) { .. }    // holding `row` over the next step: live_view
```

- The owner has its thing in a public field of type `Exclusive<SysScanDesc>`, and only that can be passed to a call that changes it. `s.sysscan()` still lends a plain view for calls that only look. A helper function takes `mut s: pgapi.Exclusive<pgapi.SysScanDesc>`.
- It has to be a field. Blood has no mutable view as a result, and a view that a method lends does not count as a use of the owner, so `step(s.sysscan())` twice would leave the first row readable.
- A thing that Postgres only lends, such as the scan in a callback, has no such handle. `pgapi.exclusive(x)` makes one with `pgsys.Raw`: the word of the caller that nobody else uses what came from it. `pgapi.done` ends it.
- What goes away with its memory context, such as a `StringInfo`, has a field of type `Handle<StringInfo>` instead: nobody has to end it. Blood can copy such a handle with `let b = a`, and then the two do not know of each other. `pgapi.handle(x)` makes one as `exclusive` does.
- **Not checked:** a type that no function hands out, such as an executor node, has no owner to hold the field. There the generated comment says that the earlier result is gone.

**An argument that keeps another borrows from it.** After `pgapi.Transaction.heap_deform_tuple(row, desc, mut values, nulls)?` the compiler refuses to free `row` as long as `values` is used. The memory context is an argument too, so after `initStringInfo(mut s, cx)` the string cannot outlive `cx`.

An operation of a service cannot say this in Blood 0.0.19. But authors never call one: each function of `pgapi` is a plain function around a private operation, and that one can:

```blood
pub fn Transaction.heap_deform_tuple(tuple: HeapTuple, desc: TupleDesc, mut values: view Datum_pointer, isnull: bool_pointer) needs { Transaction } fails { aorta.Error } {
    if false { values = no_such<HeapTuple, Datum_pointer>(tuple) }
    Transaction_2.heap_deform_tuple(tuple, desc, values, isnull)?
}
```

The branch never runs, and costs nothing. But the compiler reads that `values` may now be something borrowed from `tuple`, and holds every caller to it. A wrapper written by hand can do the same.

- The loan is on the variable that was passed. Another view of the same object, such as a second call of `state.state()`, does not know of it.
- If two arguments point at each other, as the head of a list and its member do, only the first borrows.
- If nobody has read such a function, but only inference says what it keeps, the loan is there all the same, and an `OPEN` line says that nobody has read it. `pgsys.Raw` is for what somebody has read and found to need it: a doubt of the inference takes no function away from an author.
- Where no type can say it, as for a by-reference `Datum`, the comment says "Not checked" and what is kept where.

**A condition travels as a type** from the call that establishes it to the call that needs it, so nothing is tested when it is used. Lock modes, page locks and filled slots are inferred (4.1). There are no such types for an MVCC snapshot, a bitmap scan or the next TID of an index scan: that is knowledge of one subsystem, which the requirements exclude (rows 11 to 16 of section 6).

### 3.4 Callback tables

A callback table is a struct of function pointers that Postgres calls. What there is to know of one; 4.4 says what is inferred, and 5.5 what an author writes:

| Key | Meaning |
|---|---|
| `obtained` | how Postgres gets it: a SQL handler function, a registration call, a library symbol |
| `state` | where the author's state is parked: the C member that points at it, and the context that bounds it |
| `creates`, `ends` | the member that makes the state and the one after which it is gone. A table whose members work on several states, such as an index build, scan and vacuum, lists each. |
| `wraps` | hand-written `aorta` types that stand in for C parameters, such as `SlotWriter` and `PluginOut` |
| `groups` | members that must be given together, such as the four direct-modify callbacks |

and for each member: `required` or `optional`, with evidence; every key of 3.1 and 3.3 with the roles reversed, since here Postgres is the caller; which services exist there (5.7); and `default`, what Postgres does when it is NULL.

C does not mark required members. The evidence is a caller that tests for NULL or does not, or an `Assert` such as those in `GetTableAmRoutine` (VERIFIED, 18.6) and, from 19, `GetIndexAmRoutine` (VERIFIED, 19rc1). What a member is follows from four things:

- **`required`**: an error or an `Assert` comes for it alone as soon as the table is loaded, or Postgres calls it without asking and no table in core or contrib leaves it out.
- **`error`**: Postgres asks, and raises an error if a statement needs it, as for `ExecForeignInsert`.
- **`optional`**: Postgres asks before each call, at the call or up to four calls further out.
- **`optional` and open**: something asks for it or leaves it out, and still there is a call that nobody asks before. Most are members that go together: `make_modifytable` asks for `PlanDirectModify`, and `BeginDirectModify` is then called unasked. The comment names the call and the members that are asked for with it.

Each major speaks for itself, with one exception: what is an `error` in one major and `required` in another is `required` in both, so that a layer implements the same service in all. 19 asks for `ambeginscan` when it loads an index, and 18 only when a query scans it. `PG0108` is only for `required`.

A pointer that Postgres copies to another place and calls from there, as `ExecInitSubscriptingRef` does with `sbs_fetch`, is followed to that call. A test at the other place counts only if it comes before a call from there, because the place can be in a union. A parameter of a member or a hook is never NULL if the calls prove it, or if all that core and contrib have there read it without asking and no call is seen to pass NULL. For a `void *` the second does not count: it is what an author gave for later.

### 3.5 Required state

| `requires` | The function may be called | Service group |
|---|---|---|
| `anytime` | in any normal entry, with no transaction | `anytime` |
| `session` | when attached to a database; may read the syscache in a transaction only | `session` |
| `transaction` | in a live transaction | `transaction` |
| `snapshot` | with an active snapshot too | `transaction`; the need is documented |
| `callback_safe` | also while committing, aborting or handling an error | `CallbackSafe`; must be `nothrow` |

One header can hold functions of different groups. Its service is then split by group: `pgapi.miscadmin` and `pgapi.miscadmin_tx`. Most headers need one. Otherwise the unit is the header, which answers R11: neither one catch-all service nor a division by reading and writing.

**What no type can say is documented.** `documents` is a list of sentences, each with its own `majors` if needed: locks taken and when they are released, privileges that are not checked, and conditions the author must meet. No sentence means "none found", never "none".

## 4. What the analyzer derives

[`tool/analyze`](../../tool/analyze/README.md) reads Postgres **source** with clang. It runs when Aorta is developed, once per adopted minor, and its output ships with the tool. A user's machine never runs it. The source tree must be configured and built, with assertions. All numbers here RAN on macOS arm64. Its tests, and how to run them on real source, are in its [README](../../tool/analyze/README.md#tests).

Clang turns each file into LLVM IR at `-O1` without inlining. The analyzer joins all files into one graph: 20,271 functions in 861 files for 18.6. A call through a pointer goes to every function that can get there: the analyzer follows what is stored in each struct member and global, and what is handed on as an argument. One major takes about 30 s.

### 4.1 What is inferred

| Fact | From | Becomes |
|---|---|---|
| Can raise an error | the graph reaches a jump, a function pointer or an unknown function | `fails`. "Cannot" is proven for that build |
| Needs a transaction | a path to an assertion of one, a catalog or a heavyweight lock; what the processes without transactions call is exempt | the service, `Transaction` or `Backend` |
| Who ends the result | the resource owner remembers it, or callers give it back | a linear type |
| What the result points into | the returned pointer, traced back | a `view` that borrows from it |
| NULL, or `InvalidOid` and the like | the returned value, traced; what callers test and pass | `Option` |
| The call ends an argument, or keeps it in the result | the function and its callees | `move`; a borrow |
| **The call changes what an earlier result points at** | what the call writes and frees, met with where results point (4.1.1) | `mut` of an `Exclusive<T>` |
| **A page lock is held, and which** | a function that callers switch on and off by a constant, `LockBuffer`, and the state of the buffer at each call | a guard for each constant |
| **A relation lock is held, and which** | the mode that callers opened the relation with; `CheckRelationLockedByMe` assertions | the lock mode as a type parameter |
| **An output counts only after a yes** | callers read it after true and never after false | `Option` |
| **An object must have been filled** | the functions that callers pass it to only after a yes | a separate type, `TupleTableSlotFilled` |

| **It begins something that another function ends** | what both do to the same global memory, and that callers always reach one of the endings (4.5) | a linear type, `SubTransaction`, even if the C function returns nothing |

The four above it are how the tool learns rows 9, 13, 17 and 18 of section 6. No Postgres function is named for them.

**How C passes a struct depends on the processor, so nothing goes by position.** On x86-64 a `RelFileLocator` of 12 bytes takes two arguments in the IR, on arm64 one, and a large struct result adds an argument in front. The analyzer matches arguments to C parameters by name: clang calls the parts `x.coerce0` and `x.coerce1`, and no C name has a dot. If the count still differs from the declaration, the function is left open. Before this, every argument after such a struct had its neighbor's name on Linux: in 22 to 27 public functions of each major, and in 6 to 10 of them a claim about NULL or writing sat on the wrong argument (RAN, old and new analyzer on 15.19 to 19.0). `ReadRecentBuffer` showed it by not compiling. In `ReadBufferWithoutRelcache` nothing failed: "may be NULL" sat on `permanent`, a `bool`, and was missing from `strategy`.

After that the claims for 18.6 differed between the platforms for 22 of 11,019 functions, and no argument had another name. Three things follow from the comparison:

- **A type that the IR does not show proves nothing.** Whether it names a small struct depends on the processor, and LLVM shows a union as one of its members. A struct passed by value counts as free of pointers only if it was seen to be; otherwise what becomes of its pointers is open.
- **A lock is an atomic store on arm64 and assembly on x86-64.** Both the atomic and the volatile accesses count as reads and writes.
- **Real differences remain**: `bms_num_members` calls through a function pointer on x86-64 only, so it can raise an error only there. So a claim made on one platform can accept bad code on another. **The shipped claims therefore hold on both**: `analyze --also` joins what it found on ten Linux trees with the ten of the Mac, and takes what is safe on either, as for two minors (8.4). An extension means the same on both systems. The join changed 151 functions and callbacks in one major or more, and dropped none (RAN). Linux arm64 was not read.

#### 4.1.1 What an earlier result points at

[`changes.blood`](../../tool/analyze/src/changes.blood) gives each result an address in the argument that it came from: so many bytes into it, or what one of its members points at. It collects what every function writes and frees in the same terms, through all calls, those through access method tables too. Where the two meet, the call changes the argument. No function is named for it, except that `readdir` of the C library reuses its argument.

Without more it says that 676 functions of 18.6 change something, most of them true and useless: `index_beginscan` may free the cache that only `spgGetCache` lends. So core decides, as in 4.2:

- **The two calls must be made on the same thing, one after the other, somewhere in core**, or the function changes its own earlier result. The others are listed by `--check` as `unmet` and are not claimed.
- **Freeing or moving what a member points at always counts**, also where no function of Postgres gives that out: an author can read the member. It counts for the argument itself, and not for what lies further away. `enlargeStringInfo` changes its string by this rule.
- **What core still uses after the call, or gives to it, is not changed by it.** `systable_recheck_tuple` takes the row. 8 claims fall by this, listed as `held`.
- A write counts only if the function that returned the result fills that place anew each time. A free always counts. Filling a place that is still zero is not a change.

The analysis of 18.6 alone gives 48 functions, and 54 with what the other majors show (4.2). `hash_seq_search` does not: it moves on, and the entry before stays where it is until somebody removes it.

**A result in a static buffer stays a bare address** (`timestamptz_to_str`, `pg_localtime`). Any other function may call it again, the error report included, so no argument could stand for it.

#### 4.1.2 What a result still depends on

Two people read 97 functions that `pgapi` offered and that core uses often. 22 of them accepted a memory error. What was missing falls into seven rules, in [`ties.blood`](../../tool/analyze/src/ties.blood) and [`homes.blood`](../../tool/analyze/src/homes.blood), and none names a function that it is about:

- **An argument that comes back changed is used up.** `lappend` and `bms_add_member` may move their first argument. The old one is moved into the call, and the result takes its place.
- **A flat copy holds the same elements.** What is copied by `memcpy`, or member by member, still points where the original pointed, so the result borrows the argument too. A type without pointers in it, such as `Bitmapset`, does not count.
- **New memory names its context** as well as what else the result borrows. A context that an argument leads to is that argument's; if the source does not say which one it is, the function stays open.
- **A function that returns with a lock held stays out**, if no type says so: a page locked by an argument, or one more LWLock than before.
- **What a callee keeps, the caller keeps**, also if it is a number that stands for something, such as a `Buffer`.
- **What a table knows by name stays out.** SQL, or the end of the transaction, can end a portal while an extension still holds it.
- **A release must undo what this constructor did.** Whoever gives back memory only may not end what also holds a relation: a scan from `RelationGetIndexScan` ends with `IndexScanEnd`, not with `index_endscan`.

Not found this way, and left to the answers of 2.4: a lock that only some paths take (`_bt_allocbuf`, `SearchSysCacheLocked1`), and what is kept through the parent of an argument (`ExecInitExpr`).

### 4.2 Grades, and three tests that need no judge

| Grade | Means |
|---|---|
| `proved` | It follows from the source |
| `shown` | Callers do it, above a threshold. It can be wrong |
| `strict` | Nothing is known, so this is the choice that can only refuse good code |
| open | The evidence is missing or contradicts itself. No signature |

**Core is a corpus of correct programs, so a claim that core breaks is wrong, or costs its authors a test.** `--check` holds each claim against every call in core and contrib. A `shown` or `strict` claim that more than 10% of its calls break is withdrawn or opened. What is left on 18.6:

| Claim | Functions | Calls | Broken | Functions over 10% |
|---|---|---|---|---|
| An argument is never NULL | 4,356 | 72,693 | 0 | 0 |
| The result is owned: proved, shown, strict | 98 | 2,525 | 1.3% | 3 |
| The result is not owned | 413 | 21,115 | 0.2% | 3 |
| An argument ends with the call | 123 | 5,579 | 2.2% | 3 |
| The result does not outlive what it borrows | 70 | 1,439 | 4.0% | 5 |
| The result may be missing, proved | 550 | 7,812 | 10.4% | 62 |
| The result may be missing, shown or strict | 96 | 1,541 | 3.8% | 13 |

- **The guesses that refused most good code** were "needs a transaction" for functions that the checkpointer or startup process also call, 381 of them, and "may be NULL" where no caller tests. Both rules now look at these callers.
- "May be missing, proved" stays although core breaks it: `copyObject` returns NULL for NULL. The author pays with a test.
- What is left under "outlives" is mostly the caller's own copy of a set that `bms_add_members` returns, not misuse.

**Majors check each other.** A guess that only one major makes is an accident of who calls what there: 17.11 alone said that `BufferGetPage` needs a lock. With `--with`, evidence from any major beats a guess without evidence, a demand needs a majority, and a proof of "needs a transaction" in one major counts for all, so that one source tree builds for each. Among functions with an unchanged declaration and nothing open:

| | 15 to 16 | 16 to 17 | 17 to 18 | 18 to 19 |
|---|---|---|---|---|
| Compared | 5,519 | 5,993 | 6,288 | 6,275 |
| Differ, each major alone | 56 | 273 | 115 | 96 |
| Differ, settled together | 15 | 12 | 19 | 23 |

A second agent read 30 of the 120 that were left before NULL was settled too: 15 were real. "Can raise an error" was real 13 times of 17, such as `fetch_att` in 16; "may be NULL" never, 0 of 9, which is why it is settled now. `MarkBufferDirtyHint` rightly keeps its difference: a share lock is enough before 19.

Following pointers through members and arguments (4.4) came after these tables. Compared with the analyzer before it, on 18.6: no lock demand changed, `state` changed for 140 functions, open questions for 112 and the kind of result for 11, and core breaks no kind of claim more often. The sample of 4.3 was not judged again.

**clang leaves an argument out of a file's own copy of an inline function if the file always passes the same constant.** The call then does not show it. Until callbacks were typed, the analyzer took that for "never NULL", and the core check could not see it either: `table_tuple_insert(rel, slot, cid, 0, NULL)`, the usual call, would have been refused. It now compares the copy with the full definition: a NULL that only the copy passes on is that argument. This changed 17 NULL claims on 18.6: 10 are now proved, and 7 are "not NULL" with a comment that says it is not known, because the file leaves out two pointers at once.

**A test for NULL counts only if no path goes past it.** An argument may be NULL if one of Postgres's own callers passes NULL, or if every path that reads through it has tested it first, also in the functions that get it. `SPI_fnumber(tupdesc, fname)` compares `fname` with each column, which takes NULL, and then asks for a system column of that name, which does not. An assertion is a demand, not a test. The analyzer follows the argument through conversions, merges and functions that return it, and leaves out paths that cannot be: clang writes "no list" and "the end of the list" as one block. A NULL that only leads to an error or an error code is none that an author wants, so `SPI_execute` takes a plain string. If the function stores the pointer, every reader of that member has to test it; if one does not, it is "not NULL" even where Postgres itself passes NULL, and the comment names the member. If a path reads it without a test, or gives it to something that nobody can see into, it is "not NULL", and the comment says that it is not known. An author who knows better calls `pgsys`.

**Two limits of the core check.** A caller that passes NULL has already made the answer "may be NULL", so the zero in the first row tests only the proved claims. And 87 of the functions that need a transaction are also reached from processes without one; the claim stays, because it can only refuse.

### 4.3 How often it is right

**RAN on 18.6, with the analyzer frozen before the sample was drawn.** An agent that saw neither the claims nor this document answered 96 questions from the source. The author of the analyzer, who knew the claims, then checked the 16 disagreements in the source and agreed with the judge on all of them. Both are the same family of model.

| Claim | Agreed | Disagreements |
|---|---|---|
| Page lock demanded | 11 of 12 | `XLogRegisterBuffer` needs none with `REGBUF_NO_CHANGE` |
| Relation lock demanded; any will do | 7 of 7; 6 of 6 | |
| Output counts only after a yes | 11 of 14 | 3 are set to `InvalidOid` on false, so `None` loses nothing |
| A strict duty; new memory without one | 10 of 10; 5 of 5 | |
| Needs no transaction | 12 of 12 | |
| Needs a transaction | 6 of 8 | `fmgr_info_cxt`, `RelationCacheInvalidate`: some uses have none |
| **All claims** | **68 of 74, 92%** (83 to 96%) | **all 6 refuse good code; none accepts bad code** |
| Left open: is there really a question? | 5 of 8 | 3 could have been answered |
| **Silent**: no page lock or output rule was stated | **7 of 14** | 5 lock demands and 2 outputs were missed, and these accept bad code |

The earlier facts (ownership, borrows, NULL) were measured in the first run of P8: 48 of 58 complete signatures were right in every part. That sample has not been redrawn.

**What it does not find:**

- **Changed after the freeze, and not judged again.** Running the probe on all majors showed that `ReadBufferExtended` accepted a NULL relation from 17 on, although it reads through it: a test anywhere in a function hid the read. The sample had no question about NULL, and a clean sample is not a proof. The fix changed 135 of about 10,500 NULL claims for arguments on 18.6: 3 now refuse NULL, 25 now allow it, and the others changed grade.
- **A demand that few callers show.** `visibilitymap_clear_locked` asserts an exclusive page lock, and the analyzer does not read that assertion yet. This is the cheapest next step.
- **A relation that reaches the call through memory.** So nothing is said about the lock mode for `index_insert` and `FlushRelationBuffers` (rows 13 and 16).
- **The content of function pointers that core does not fill.** The table of targets closed 18 functions and opened 7: most open results come from memory, such as a hash table, not from a pointer to a function.
- Which arguments must belong together, and privileges. These are for section 8.

### 4.4 Callbacks

RAN on the five majors, on macOS arm64 and Linux x86-64; the probe was [`callbacks`](https://github.com/eeeebbbbrrrr/aorta/tree/598b238597a49131d28935ab705170858d65c6af/probes/rules/callbacks). For every hook variable, function pointer in a struct and parameter that is a function, `--callbacks` says what Postgres guarantees when it calls and what it expects back. The **calls** are the evidence: what is passed, what is tested, what happens to the result. **Implementations** in core and contrib are habits and count from three on. Everything else is listed as open.

What 18.6 has, settled with the other majors, and how many of the callbacks that core calls have an answer:

| | In the headers | Called in core | Transaction | Error allowed | Required or not | Result's lifetime | Arguments: NULL |
|---|---|---|---|---|---|---|---|
| Hooks | 35 | 34 | 24 | 24 | | 29 | 55 of 72 |
| Table members | 415 | 400 | 265 | 197 | 353 | 350 | 652 of 774 |
| Parameters | 149 | 137 | 71 | 44 | 127 | 107 | 106 of 155 |

**Core's own callbacks break 20 of 1,438 facts.** At least 17 of them are true facts that one implementation may ignore: `evalfunc` gets NULL for `isnull` from callers that want no result (13), `object_field_start` can get no name (3), and `execPlaceToPage` may not raise an error because it runs in a critical section, although core's own has an `elog(ERROR)` for the impossible case.

**Two blind samples**, frozen before a judge that saw no claims read the source. Same family of model as the author. An answer is wrong if it accepts bad code, strict if it refuses good code.

| | Callbacks | Right | Wrong | Strict | Open |
|---|---|---|---|---|---|
| First sample | 68 | 473 | 28 | 11 | 93 |
| Second sample, after the corrections | 40 | 167 | 3 | 0 | 163 |
| of it: hooks | 9 | 33 | 0 | 0 | 38 |
| of it: table members | 19 | 91 | 2 | 0 | 75 |
| of it: parameters | 12 | 43 | 1 | 0 | 50 |
| of it: only calls, no implementation in core | 17 | 67 | 0 | 0 | 72 |

- The first sample also called 11 results ignored that callers do look at. That rule now speaks of pointers only.
- 21 of its 28 wrong answers said that no lock is held, or interrupts, after a look at the nearest callers only. **This is now always open.** It is most of the difference in the last column, so the second sample is not simply better: it says less.
- The three wrong answers of the second: an `ErrorContextCallback` may not raise an error; `ExprEvalStep.d` is a union and no callback; `readstoplist(wordop)` may not return NULL. The first two rules were corrected afterwards, and that is not judged again.
- **Five claims of the first sample that accepted bad code are corrected** (RAN, not judged again): logical decoding callbacks that can run without a transaction in a walsender, `tuple_insert_speculative`, which gets NULL for `bistate`, and `index_bulk_delete(callback)`. The last is now required and says that some calls ask for it and others do not.
- **Evidence from calls alone was no worse than with implementations.** That holds for what a call shows. What a habit shows, such as how long a result must live, stays open for them.

**"A transaction is open" is `shown`, not proved.** It is claimed only if no way was found from outside a transaction to the call. If there is one, the claim is open and names it. A way ends where the source shows that nobody takes it:

- at a function that every path of asserts a transaction or relies on one;
- at a branch that the constants handed down from outside exclude;
- after a call that gave something only a transaction can own;
- at a pointer to a function, unless every caller on the way names the function that it passes.

A pointer read from a global variable, such as the list of what runs at exit, leads to everything that core puts there.

This replaces a limit of eight calls, which was a judgment. On 18.6, 254 of 571 callbacks have a transaction, 106 may not, and 211 are open; for 71 of those, no way was found from the start of the server at all. Some of the ways that remain are real: `IdentifySystem` sends rows from a walsender, so `TupleTableSlotOps.clear` runs without a transaction. Others are not: `SendTimeLineHistory` cannot reach the planner, and the analyzer does not see which receiver it uses. Those claims are open, which costs the author, never the server.

**Whether the hook that was there before must run is open for every hook**: no hook has three implementations that all show it. So the author has to say it (5.4).

### 4.5 What begins and must end

RAN on the source of all five majors on macOS arm64. `BeginInternalSubTransaction` returns nothing, and forgetting to end it is an error that no C compiler sees. The analyzer finds such pairs without a list of names:

- **An effect**: a function changes global memory, such as a stack pointer, a counter or a flag, and another changes it back.
- **A duty**: those that begin also reach an ending on every path that returns, or hand the duty to their own callers. From ten calls on this counts as shown. With fewer the claim is `strict`, and one caller alone is only a question above the function.
- If the change depends on the result, so does the duty: `LWLockConditionalAcquire` gives an `Option`.

| Begins (18.6) | Ends | Calls that do, and do not |
|---|---|---|
| `BeginInternalSubTransaction` | `ReleaseCurrentSubTransaction`, `RollbackAndReleaseCurrentSubTransaction` | 3, 0; so `strict` |
| `SPI_connect`, `SPI_connect_ext` | `SPI_finish` | 27, 0 |
| `XLogBeginInsert` | `XLogInsert` | 120, 0 |
| `PushActiveSnapshot` and two like it | `PopActiveSnapshot` | 44, 2 |
| `LWLockAcquire`, `LWLockConditionalAcquire` and three more | `LWLockRelease` | 520, 16 |
| `ReplicationSlotAcquire`, `ReplicationSlotCreate`; not in 19 | `ReplicationSlotRelease`, `ReplicationSlotDropAcquired` | 11, 0 |
| `SetupHistoricSnapshot`, `pq_startmsgread`, `pgstat_report_wait_start` and three more | one or two each | 100, 0 |

Seven more pairs have one caller each, such as `InitWalRecovery`; those are questions, not types. A single major with too few callers is settled by the others, as in 4.2. The types refuse a subtransaction left open, ended only if nothing fails, or ended twice, and an SPI connection never finished ([`refused.blood`](../../tool/bindgen/tests/programs/refused.blood)).

**What runs after an error, and what does not** (02, section 2.5). An ending *runs* if core calls it in the branch after a caught error, as PL/pgSQL calls `RollbackAndReleaseCurrentSubTransaction`. It *does nothing* while an error waits if such a function also changes its memory back: then the abort does its work. `ReleaseCurrentSubTransaction`, `SPI_finish`, `LWLockRelease` and `PopActiveSnapshot` are of this kind. If neither shows, the function says so as `OPEN`.

**If the ending itself fails**, its handle is gone. Where core then ends the same thing in another way, a second function hands it back: `ReleaseCurrentSubTransaction_or_back(move s) -> Option<(SubTransaction, aorta.Error)>`. The ordinary function does not change, so the ordinary caller pays nothing.

**What else needs the thing.** Some functions do nothing unless it was begun. Before any call they ask for its global memory, and return if it is zero, as `_SPI_begin_call` does with `_SPI_current`. Such a function takes a view of the thing, `during` in the claims, in two cases:

- It calls that a mistake: it raises an error or returns a negative number. The callers of one such function must show that the thing was begun, and then all of them need it.
- It only asserts it, and nine of ten callers have begun the thing.

On 18.6 those are 17 functions of SPI, such as `SPI_execute` and `SPI_prepare`, five of `XLogRegister..` and `XLogSetRecordFlags`, and two more. So neither a query without a connection nor data for a record that was written already compiles.

**Which one it is.** If all that begin a thing take an argument of the kind that its end takes, the thing remembers that argument, and the end does not ask for it: `LWLockRelease(move held)`. A function that begins one without a word of which is left out. The thing does not borrow the lock (5.1), so nothing says that the lock's memory must last as long.

**A transaction that the function starts itself.** What `StartTransactionCommand` does after its start says nothing about its caller, so it needs no `Transaction`. The same goes for what calls it before anything that needs one, such as `BackgroundWorkerInitializeConnection`. What ends a transaction does not ask for the service either. That one is open only between the two is not in the types: Blood cannot take a service back, and a value that stands for the transaction would have to be an argument of all 4,000 operations that need one.

**What ends more than it is given.** `CommitTransactionCommand` and the two ends of a subtransaction also give back what is still open: relations, buffers, locks. No argument stands for that, so they need `pgsys.Raw`. The linear value stays: `raw` takes away the claims about owners, not what a function begins or ends. So a transaction that is started and never ended does not compile.

**What the thing keeps.** `XLogRegisterBuffer` hands a buffer to the record that is being built, and `XLogRegisterData` hands over data. In an answer the thing is a place like any other: `"kept": {"buffer": ["XLogInsert"]}`. The function then takes the thing by `mut`, and it borrows the argument until its end. So a buffer cannot be unlocked before `XLogInsert`.

**A lock only if the answer is true.** `"locks": "buffer LockBuffer 2 BUFFER_LOCK_EXCLUSIVE"` in an answer says how the argument is locked after the call. For a function that returns a truth value the operation gives an `Option` of the guard, as `ConditionalLockBuffer` does. Give the whole answer to a function of yours and match on it there: Blood 0.0.19 refuses to end a borrowing value that a pattern took out in the function that made the call.

**What it misses**: a duty that is not in global memory, such as `LockRelationForExtension`. Nor one that is only a convention: `SetUserIdAndSecContext` has to be called again with the old user, and only its comment says so.

## 5. Generated shapes

`pgapi` is one generated file, `src/pgapi.blood`, in the package `pgsys` that is made for each install (01, section 9). It is a namespace of its own, so an author writes `pgapi.table_open`. It is in that package because `pgsys` already contains the `aorta` types that its signatures name. `tool/bindgen` writes it from the headers and `rules/contracts.jsonl` (`plan.blood`, `join.blood`, `typed.blood`).

**All headers of all five majors compile** (RAN: `blood check` of the whole package, macOS arm64). The calls that extensions need most also run in a server of each major: open and scan a table, look up and copy a catalog row, pin and lock a page, begin and roll back a subtransaction ([`typed.blood`](../../tool/bindgen/tests/src/typed.blood)). 36 known mistakes are refused, nine of them in callbacks, each for the reason that is written above it, and correct programs are accepted, on all five ([`programs`](../../tool/bindgen/tests/programs/)).

| | 15.19 | 16.15 | 17.11 | 18.6 | 19rc1 |
|---|---|---|---|---|---|
| Functions with a full contract | 5,526 | 5,893 | 6,243 | 6,504 | 6,658 |
| With a note about something unknown | 57 | 63 | 58 | 61 | 63 |
| Left out | 1,298 | 1,385 | 1,284 | 1,355 | 1,404 |
| `blood check`, seconds | 7 | 8 | 9 | 11 | 12 |

**A contract is used only for the signature that it was learned from.** Users have other minors than we read, and a fix can change a function: `remove_useless_self_joins` returns a list in 18.6 and a `bool` in 18.7. The contracts have both, and a minor that comes later may have a third. So `bindgen` compares `c_type` in each contract with the headers of the install: the result, and the number, order and types of the parameters. It also checks that the contract is possible for those types: a `bool` cannot be NULL. If no contract of this major fits, it takes that of the nearest major whose signature does. If there is none, the function is only in `pgsys`. `report.txt` lists each case. A function that a major got in a minor version which we did not read has the contract of another major with the same signature, and its comment says so.

`typed.txt` beside the package says why each function was left out. The same goes for callbacks. `callbacks.json` holds the text that the build of an extension needs for each (5.4).

### 5.1 Types and services

| C | Blood |
|---|---|
| a pointer, `HeapTuple` | a type with the C name, of which there are only views. **The address of the view is the C pointer**, so lending costs nothing |
| a handle that is a number, or a pointer that every function gives with the same duty: `Buffer` | one linear type with the C name |
| a result that must be given back | a linear type that **lends the C type by a method**: `t.tuple()`. After the end the compiler refuses what it lent |
| new memory | a `view` from a context. If a function frees it early, a type for that, such as `OwnedHeapTuple`, which need not be ended. **Only if it is no more than memory in its context**: what holds a file, a segment, a registration or memory elsewhere has to be given back, and is linear, as `ParallelContext` and `LogicalTapeSet` are. An answer says so for each, with the reason |
| a plain number | the type in `pgsys`: `pgsys.Oid`, `u32`, `pgsys.Datum` |
| a lock taken by a constant | a guard that borrows what it locks: `BufferShare`, and `BufferExclusive`, which lends a `BufferShare` |
| a relation's lock mode | `Table<RowExclusiveLock>`. `t.row_exclusive()` exists only for modes that are at least that strong. A mode chosen at run time is `AnyLock` |
| an output or a filled object | `Option` |

**Names come from the source, by rule.** The only words in the generator are English verbs such as "release" and "end".

| Name | Rule | Examples |
|---|---|---|
| Function | the C name | `table_open` |
| Owned type | the function that ends it, without its verb. "Owned" goes in front if a C type has that name, and "EndedBy" if two functions would give one name, as `relation_close` and `RelationClose` do | `ReleaseSysCache` gives `SysCache`, `systable_endscan` gives `SystableScan`, `index_endscan` gives `OwnedIndexScan` |
| Method | what most functions call a parameter of that type | `tuple`, `rel`, `scan` |
| Guard | the C type and the constant's words that the function's name does not have | `BUFFER_LOCK_EXCLUSIVE` gives `BufferExclusive` and `LockBufferExclusive` |

```blood
pub fn grow(oid: pgsys.Oid, s: SysScanDesc, f: i32) -> u32 needs { Transaction } fails { Error } {
    let r = table_open(oid, AccessShareLock {})?
    defer table_close(move r, AccessShareLock {})
    let .Some(t) = Transaction.SearchSysCache1(1, 2)? else { return 0 }
    defer Transaction.ReleaseSysCache(move t)
    if !Transaction.systable_recheck_tuple(s, t.tuple())? { return 0 }
    Transaction.RelationGetNumberOfBlocksInFork(r.rel(), f)?
}
```

- **Services are `Transaction` and `Backend` in the inferred module.** `Fields` reads structs.
- **An `assert` cannot stand while something is open**: it ends the process, and Blood refuses to lose a linear value that way. Return what was found and assert outside.
- What is begun does not borrow the argument that it remembers for its end. Blood 0.0.19 also refuses to pass a borrowing value that came out of a pattern to a call that can fail, and that would make `LWLockConditionalAcquire` useless.
- Functions generic over a lock mode are plain functions, because a service operation cannot be generic (CHECKED). Each calls an operation whose name ends in `_any` and takes the mode as a number.
- **A context is an argument**, `cx: MemoryContext`, of each function whose result lives in one. The call makes it the current context and puts the old one back. `pgapi.here().cx()` is the current one.
- **Header moves.** A service is named after the header that declares the function in the newest supported major. 96 functions have moved at least once (P5). Author code does not change.
- **A function missing in some majors** is missing there. Author code gates it with `@pg.only`, and the build error names the range.
- **A signature that changed** follows each major. A rule may give one shape for all, where an added argument has a value that means "as before".
- **Left out**: every function with something open, and those that end two things at once, such as `UnlockReleaseBuffer`. For seven headers of 18.6 that is 41 functions of 247.

### 5.2 Field access

`x.get()` copies the struct behind any view of `pgapi`, and needs `pgapi.Fields`. Pointers in the copy are raw, since nothing says how long they last. Writing a field is raw.

### 5.3 Structs that own

Two ending functions that core uses for the same results give one type; two that it never mixes give two, so `systable_endscan` does not take a scan from `systable_beginscan_ordered`. If every function returns a C type with the same duty, that type itself is the owned one, such as `Buffer`.

### 5.4 Hooks

**The contract of a callback is a service in `pgapi`, and what an author writes is a layer for it.** Nothing else is needed: `aorta` finds the layer in the source of the project, writes the function that Postgres calls, and installs it when the library loads. [docs/callbacks.md](../callbacks.md) explains it to authors. RAN on five majors ([`callbacks.blood`](../../tool/bindgen/tests/src/callbacks.blood)).

```blood
// generated, in pgapi
pub service ExecutorStart_hook {
    /// OPEN: whether the hook that was there before, or standard_ExecutorStart, must run
    fn call(move h: ExecutorStart) -> Chained fails { aorta.Error };
}
pub struct ExecutorStart { pub queryDesc: view QueryDesc, pub eflags: i32, priv before_: Before }

// the author's
pub layer OnStart: pgapi.ExecutorStart_hook needs { pgapi.Chain } {
    fn call(move h: pgapi.ExecutorStart) -> pgapi.Chained fails { aorta.Error } {
        look(h.queryDesc)?
        h.next()?
    }
}
```

- **`h` can be used up once.** `h.next()` calls the hook that was there before, or `standard_ExecutorStart` if there was none, with the parameters as they are now. Most hooks have no such function (27 of 34 in 18.6). Then `next` does nothing if the hook has no result, and is `.None` if it has one, or if Postgres does work of its own only when there is no hook (`"without":"work"`). A function is a default only if it is called on no path that the hook is on: `build_joinrel_partition_info` in 19 runs after `joinrel_setup_hook` too. `h.skip()` says that the rest does not run. Doing it twice is `use_after_move`.
- **`Chained` is the proof.** Only `next` and `skip` give one, so a hook that forgets the chain does not compile, also on one path. An error needs nothing: the statement ends. A hook with a result returns that instead, which in practice comes from `next`; one that lives in memory gets `cx` as a second parameter.
- **The parameters are fields**, so one that a major adds makes no difference to a layer that does not name it: `planner_hook` is written once for 15 to 19. They have the names of the header's `typedef`.
- A clone of `h` would go on twice. Nobody writes that by mistake, so nothing prevents it.
- **The error is at the author's line**, and the compiler names a missing or an extra member. A service that Postgres does not provide at that point is refused too.
- **An operation that cannot fail does not say `fails`.** One that may fail where the contract allows no error does not compile.
- Each open question is a comment in the service. About memory the type is then the strict one, such as `Option` for a pointer: a wrong guess there corrupts something. About errors and transactions it is the other way round. In Postgres nearly everything runs in a transaction and may raise an error, so an operation has `fails` and may need `pgapi.Transaction` unless something speaks against it. Being strict there would only take away what every C extension does.
- **`must not` needs a reason**, and the comment gives it: a call in a critical section or in a signal handler, or one in something that `AbortTransaction`, `CleanupTransaction`, `AbortSubTransaction`, `CleanupSubTransaction`, `proc_exit`, `shmem_exit`, `errfinish` or `EmitErrorReport` calls, at most five calls away and with no pointer in between. Of a signal handler only its own calls count. These names, and those that set up a signal handler, are the only ones for it. A function that is only called until the call it was given to returns is where its author calls it, so other callers say nothing about it. 54 callbacks of 18.6 must not raise an error, `assign_hook` of a setting among them: `AtEOXact_GUC` calls it during an abort. One reason has an exception: if core itself starts a transaction in such a callback, as in one for `before_shmem_exit`, errors are part of what it is for.
- **An answer for each event.** If every call passes a constant of a named type, such as `XactEvent`, the contract has an answer for each constant: what holds at the call that names it. After `CommitTransaction`, `PrepareTransaction` or `CommitSubTransaction` has made a call that the abort makes too, an error comes too late. If the answers differ, each event has a service, `callbacks.RegisterXactCallback_callback_pre_commit`, because a layer has the same services in all its operations. An event without a layer does nothing. In 18.6 eleven callbacks are called with such constants, and only for `RegisterXactCallback` and `RegisterSubXactCallback` do the answers differ.
- **`none` needs a way** from a place without a transaction that a program can go: through direct calls, a table in a global variable, or a pointer that only one function is behind. A test of `IsTransactionState()` counts like an assertion.
- An error or a trap in the layer becomes a Postgres error. Where none is allowed it becomes a `WARNING`, and the result is zero.
- A number that the callback has to write through a pointer is part of its result, so `amcostestimate` returns five numbers.
- The layer must be `pub`. Two layers for one hook, or a missing layer of a table (5.5), are mistakes that `aorta` reports itself (PG0108).
- The layer may need `pgsys.Raw`, `aorta.Mem`, `aorta.Log`, `pgapi.Backend`, `pgapi.Fields`, `pgapi.Chain` and, if the contract says that a transaction is open, `pgapi.Transaction`. It cannot get services of the author's own.
- `x.get()` copies the struct behind any view of `pgapi`, through the service `Fields`. Pointers in the copy stay raw, since no contract says how long they last. `pgapi.put(cx, value)` puts a struct where C can keep it.
- **`emit_log_hook` is offered, and must not be used yet.** The server calls it with an error in flight, where a call into Postgres loses messages or crashes (02, section 8.1). Its contract allows no error and no transaction, but nothing stops a call through `pgapi.Backend`.

The `@pg.hook` form with its modes is 05's, and would be written on top of this.

The C side, one wrapper and one saved pointer per hook an extension uses, is emitted by 04. Modes such as `before`, `after` and `depth()` are 05's.

### 5.5 Callback tables

A table has the form of 5.4. Every such struct in the headers has it: 15 has about 20 and 19 about 25, among them `FdwRoutine`, `IndexAmRoutine`, `TableAmRoutine`, `TsmRoutine`, the custom-scan tables and `OutputPluginCallbacks`. `IndexAmRoutine` gives several services: `IndexAmRoutine_calls` has the required members, and each other member has its own, such as `IndexAmRoutine_amgettuple_calls`. A table whose members may run without a transaction has them in a service such as `_DestReceiver_calls_anytime`. A layer for one of them needs the others that are required. The author's handler then writes the plain members and has the functions filled in:

```blood
r.write(pgapi.IndexAmRoutine_table.fill(pgsys.IndexAmRoutine { type: pgsys.T_IndexAmRoutine, amstrategies: 1, ..r.read() }))
```

It exists for parameters too, and there **the state has the author's type**. A layer for `callbacks.table_index_build_scan_callback` whose operation takes `mut state: Rows` makes `aorta` write that service and the function `callbacks.table_index_build_scan(.., mut callback_state: Rows)`, which passes both. So the two sides agree or do not compile. A second one gets a name behind it: `callbacks.table_index_build_scan_callback_count` is used by `callbacks.table_index_build_scan_count`. The plain function stays in `pgapi`, with an `OPEN` line. Where a callback must keep what it was given, nothing says so yet.

Not done: tables that must exist before the first connection.

### 5.6 Globals, constants, macros

`pgsys.Globals` has them all, with `read` and `write`, and needs `pgsys.Raw`; volatile ones go through a C accessor (01). Constants have no contract. Macros with arguments are functions of `pgsys`, from `rules/macros.txt` (01 §7.3). `bindgen` writes each as a C function into `macros.c` beside the bindings.

The analyzer reads them like any other function: with `--macros rules/macros.txt` it writes the same C functions for each major, compiles them against that source tree, and infers what they do from the functions they call. So a macro has a contract too, and `pgapi` offers it: `SearchSysCache1` gives a tuple that must be released, and `RelationGetDescr` lends what lasts as long as the relation. Callers of a macro cannot be seen, since the preprocessor has replaced it before the analyzer looks. What only callers could tell was therefore read, in the definitions, and stands in `rules/reviewed.jsonl` like every other answer.

### 5.7 The entry table

What exists at each kind of entry. There is no file for it: `tool/schema` knows the entries that it writes, and for callbacks the services follow from the inferred contract (4.4). Glue provides exactly those (00, section 5.1).

| Entry kind | Wrapper | Groups |
|---|---|---|
| `sql_function`, `trigger`, `executor`, `planner`, `utility` | normal | all |
| `parse` | normal | all |
| `callback_scan`, `callback_plan`, `callback_am`, `pre_commit` | normal | all |
| `decode` | normal | `anytime`, `session`, catalog reads |
| `authentication` | normal | `anytime` |
| `init` | normal | `anytime`, settings |
| `worker` | normal | `anytime`; `session` after connecting; `transaction` inside `aorta.transaction` |
| `xact_event` (other than `pre_commit`), `invalidation`, `exit`, `context_reset` | no-throw | `callback_safe`; never a release of something a resource owner holds |
| `redo` | normal, but an error ends recovery | page access only (05, section 9) |
| `error_in_flight` | 02, section 8.1 | none, or `callback_safe` for `finally` |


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

These come from reading callers. Each is beside an accepted program in [`probes/rules/misuse/types`](https://github.com/eeeebbbbrrrr/aorta/tree/0493fb3abe7b674d8828195c834abd7abfedaf26/probes/rules/misuse/types), checked against signatures only:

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

**What `pgapi` refuses.** [`refused.blood`](../../tool/bindgen/tests/programs/refused.blood) has rows 1 to 6, 9 (the missing test), 10, 13 (catalogs), 17 and 18, and passes on five majors. Rows 7 and 8 are refused too: 8 is in [`kept_views.blood`](../../tool/testing/live/wrong/), and 7 was tried by hand and has no test yet.

**Not caught:** 9 (the recheck), 11, 12, 14, 15, 16, and `index_insert` in 13. Their types would be special knowledge of a subsystem, which the requirements exclude. Two of the functions are raw: `index_beginscan_bitmap` is only in `pgsys`, and `index_insert` needs `pgsys.Raw`.

The limits are those of 00 section 4.3: these are catches by an incomplete checker, not proofs. Section 8.2 lists what they miss.

## 7. Coverage and reports

- `typed.txt` beside the bindings counts what each major has in full, in part and not at all, with a reason for the last (2.1). `aorta show NAME` says the same of one function.
- From M6 on, every function that `contrib`, `src/pl` and `src/test/modules` use must have a contract that was read from C. Every other one says that it is inferred, or is only in `pgsys` (R14).
- **A new minor does not break a user's build.** An answer counts as long as the C type is the same. When the new minor was read, the contracts hold on both sides of the change (8.4).

## 8. How the rest gets written

People and agents get only what inference leaves open. For 18.6 that is 1,186 functions:

| What is open | Functions | Who answers |
|---|---|---|
| What the result points at or comes from | 494 | an agent |
| Which context its new memory is in | 274 | an agent |
| No source in this build | 134 | nobody until a build has it |
| How long an argument is kept | 132 | an agent |
| Ownership: ends it, takes it over, must go to a function | 93 | two refuters |
| `va_list` and `...` | 29 | `omit` |
| Lock state on return, callbacks | 30 | two refuters |

They also write what no type can say: the sentences in `documents` (3.5), and the groups of arguments that belong together (8.1, #3). And they look at what the analyzer is silent about in headers for buffers, pages, slots and scans, because half of a small sample was missing there (4.3).

1. **The functions that extensions use most** come first, a header at a time.
2. **A draft** gets the claim with its grades, the evidence (`--evidence`), and the source in five majors. It may answer `raw`. It cannot overrule a `proved` claim without naming it and giving an argument.
3. **The tool checks** that cited symbols exist in every major in range, that no proved claim contradicts the draft, that the code compiles in all majors, and that **core does not break the rule** (4.2).
4. **A second agent tries to refute it**, given the rule and the source but not the reasoning. Headers for scans, slots, buffers and pages get two who do not see each other's work. A disagreement goes to an agent that studies every caller.
5. **A reviewing agent that took no part** checks every overruled claim and a random sample. More than one error in fifty, and the batch is redone. The maintainer is asked about goals, not about Postgres internals that can be looked up.

`reviewed` records who did which. The order of work follows value: what `aorta` uses, hooks and callback tables, the headers that extensions include most, then the rest.

**A service has room for some 4,080 operations**, and `Backend` needs more. Blood 0.0.19 fails with "inconsistent access input" beyond that. No single constant sets the limit, so there is nothing small to change in Blood. So for authors `pgapi.Backend` is a bundle of private services, `Backend_1`, `Backend_2` and so on, with up to 1,000 operations each:

- **Authors do not see the parts.** They write `needs { pgapi.Backend }`, `provide { pgapi.Backend }` and `pgapi.Backend.table_open(..)`, whatever part an operation is in. So a minor release, an extension's own headers or a new contract can move operations between the parts, and no source changes.
- **A function of `pgapi` is a plain function** around the operation. It holds what an operation cannot say, such as a loan. One that needs `pgsys.Raw` has no operation at all.
- **An operation that lends through a `mut` argument gives the bare address of what it lends**, and the function around it makes a view of it. Else Blood would hold the argument for as long as the result of the inner call.
- The module is cut into files of some 2 MB, `pgapi.blood`, `pgapi_2.blood` and so on. If a file is over 4 MB, Blood may check everything again after each edit.

**What audits found.** Auditors read functions in every major and looked for a program that the contract accepts and that breaks memory. A sample says nothing about functions outside its kind.

| Audited | Functions | Accept a memory error |
|---|---|---|
| Reviewed answers, first round. The danger was mostly known, but only written in `documents` | 150 | up to 37 |
| Reviewed answers, second round: the types must be safe by themselves, or the answer is `raw` | 103 | 4 |
| Inferred contracts that `pgapi` offers, of functions with pointers that three or more files use | 97 | 22 |

| Inferred contracts, picked at random, after correcting them class by class | 50 | 18 are unsafe, not all of them in memory |
| Inferred contracts of the hard kind | 60 | 20 are unsafe, 12 of them in memory |
| Whole answers for the functions that extensions use | 100 | 7 are unsafe, and corrected since by their kind |
| Whole answers, picked at random from all 2,000 functions and macros that have one, after those corrections | 100 | 2 are unsafe, and corrected since by their kind |

The last two did not say that the object lies in the current memory context, or points into it. `systable_beginscan`, `CreateQueryDesc`, `CreateDecodingContext`, `GetCachedPlan` and the functions that make a `dsa_area` had the same gap, and are corrected too. Two more of the 100 had a comment that lacked something, and none was too strict.

So `pgapi` does not make Postgres's API safe today, and correcting inference class by class did not bring the share down. For the 1,290 functions that core's own extensions use on any of the five majors, and for the 420 macros, the contract is therefore an answer. The comment above each operation says "was read from the C code" or "was inferred": trust the second less.

### 8.1 Rules for drafters

Decided by reading every caller in core and contrib of five majors, and by C tests. The analyzer now applies 2 and 7 by itself, and 1 through 4.2.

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
| Hold an LWLock or page lock across a subtransaction that fails, or across SPI | an aborted subtransaction releases every LWLock, so the guard protects nothing (VERIFIED, `AbortSubTransaction`) | Nothing ties the lock to the subtransaction, and code that holds a lock may call anything else that its function may |
| Advance a scan inside a subtransaction that began after it | Postgres raises an ERROR if the scan has to move to another page | Nothing ties the scan to the subtransaction it began in |
| Pass `InvalidBlockNumber` to `ReadBufferExtended` | RAN: it adds a block to the relation. `Storage.extend` is the operation for that | A block number is any `u32` |
| Read the active snapshot, user ID or a setting between a caught error and its abort | the failed code's value (02) | State of the backend, not of a value |
| Allocate in the current context, store the result in an argument that lives longer, then reset that context | the argument points at freed memory (`transformWindowFuncCall`) | An author would have to reset a context in the middle of the work. The argument's type does not say which contexts it leads to |
| Values, TID and row type that do not match the relation | wrong index entries or misread columns | Known only at run time |

### 8.3 A new major

Adding a major: run 01 and the analyzer over it, settle its claims with those of the others, extend ranges for everything unchanged, and review what is new, open or stale. From 18.6 to 19rc1, 23 of 6,275 settled signatures changed under an unchanged declaration. From P5, 145 to 432 declarations change with each major. Bodies change more often than declarations; the number has not been measured (RULES-P5).

### 8.4 A new minor

Postgres has new minors every three months. They change what functions do: 15.20, 16.16, 17.12, 18.7 and 19.0 changed the C code behind 117 of the functions that have a reviewed answer. For most of them the answer stayed the same. But `SPI_finish` drops some cursors now, and `heap_getattr` can raise an error for a row value whose type was altered.

**A contract holds for the older and the newer minor of its major**, because an extension that was built with 18.6 also runs on 18.7:

- `analyze` reads both source trees, and [`minors.blood`](../../tool/analyze/src/minors.blood) joins what it found. This is no vote, as between majors (4.2). Where the two differ, what is safe on both counts: the function can raise, its result can be NULL, an argument is kept, a transaction is needed. If one returns something else than the other, or ends an argument that the other leaves alone, that is an open question.
- Two signatures in one major are two contracts, and `bindgen` takes the one that fits the headers (5).
- An answer is written for both. Its documents say "newer minors" where the two differ.
- `since` and `until` name the minor that added or dropped a function of the server that the caller links to. A macro or an inline function can need a new one too: `heap_getattr` calls `heap_datum_check` from 18.7 on. So an extension that uses it and was built with 18.7 does not load on 18.6, as any C extension. The comment and `aorta show` say so. `aorta package` says for a whole library on which minor it loads ([`since.txt`](../../rules/since.txt); 06, section 12). **Whoever wants one library for all minors of a major builds it with the oldest.**
- A release candidate makes no promise about its binary interface. Contracts for 19 hold on 19rc1 and 19.0, but an extension has to be built again: `PlannerInfo` and `vac_estimate_reltuples` changed between the two.

**No answer gets out of date in silence.** [`rules/read.txt`](../../rules/read.txt) has a digest of the C code that each answer was read from, for each major. The code counts without comments and white space. [`reread`](../../tool/reread/README.md) lists the answers whose code is different in a given source tree. It looks at the functions that the answer names as evidence, not at those that they call.

For the next minor:

1. Unpack the source of each new minor. `reread TREE..` lists what changed. It needs no build and takes a second.
2. Read both versions of each function on the list. Change its answer so that it holds for both, let a second reader try to refute that, and then run `reread TREE.. --accept FUNCTION`.
3. Configure each tree with assertions, build it, and install it into a directory inside the tree. Run `analyze` on the trees of the minors that the contracts name now and on the new ones, the older first ([how](../../tool/analyze/README.md)). It prints a line for each function about which two minors differ. Keep the trees of the earlier minors in the list, since the contracts are made anew from all of them.
4. Add the symbols of the new minors to `rules/since.txt` with `tool/linux/since`.
5. Compare the headers for changed signatures, and for macros that have become functions. Then run the tests of `tool/bindgen/tests` with the old installs and with the new ones, and the complete tests once with each.

## 9. Probes

Done: F7 (shape), F8 (scale), F9 (analysis), P2 and P8 (section 4). P3 is answered in 9.1: the target was not met. **P7: do these misuses do damage without an error, and can types refuse them? Yes, and mostly (section 6, rows 9 to 18).** Four C programs in [`probes/rules/misuse`](https://github.com/eeeebbbbrrrr/aorta/tree/0493fb3abe7b674d8828195c834abd7abfedaf26/probes/rules/misuse) return a row that never existed, fetch `k=99` for `k=10`, put an index entry into the wrong index, and empty a page of a table under `AccessShareLock`. Each has the correct use as its control. The C programs RAN on 15 to 19, on macOS with assertions and on Linux x86-64 without. Open, with P3 kept for its repeat in RULES-W9:

| ID | Question | Smallest program | Expected | Fallback |
|---|---|---|---|---|
| RULES-P3 | How often is an agent's draft wrong? | 5 headers of different kinds, about 200 functions, drafted twice, refuted, and judged from the source | under 2% wrong after refutation. **RAN: 11.3% before, 3.1% after** (9.1) | taken: a stricter workflow (section 8) and more `raw` for scans, slots and buffers |
| RULES-P8 | How much of each function's contract can be inferred, and how often is it right? | the analyzer over five majors; core as a test; a blind judge | **RAN**: 85% with nothing open; 68 of 74 claims of the new kinds right, and the 6 others only refuse good code; 7 of 14 silences right (4.3) | rules and agents for what is open |
| RULES-P4 | Does the shape hold against the real server? | `access_table`, `lsyscache`, `ExecutorStart` and a five-member FDW, generated, on five majors with assertions | **RAN: yes**, but for the FDW ([`tool/bindgen/tests`](../../tool/bindgen/tests/)) | |
| RULES-P5 | How many cited definitions change between two minors and between two majors? Between minors 83 to 96 of the reviewed functions in each major, 117 in all, about 6% (RAN with `reread`, 18.6 to 18.7 and the like). Majors are open. | hash every function body in 18.x and 19 | under 15% per major | hash the control-flow facts instead of the text |
| RULES-P6 | Does a callback table with every member present compile, and how large is it? | `TableAmRoutine` with stub companions on 15 and 19 | builds; only used wrappers are linked | emit wrappers only for companions that exist |

### 9.1 RULES-P3: how often a drafted rule is wrong

**RAN once, by hand, in M0**, before inference existed. Two agents drafted 219 functions of `genam.h`, `tuptable.h`, `resowner.h`, `bufmgr.h` and `lsyscache.h` in 18.6, separately. Four others each tried to refute half of one draft. A judge, also an agent, read the source of every wrapped function.

| Claim | Wrong before | After refutation (95% interval) |
|---|---|---|
| Ownership and release | 0 of 227 | 0 (0 to 1.6%) |
| Nullability, "none" values, outputs | 4 of 295 | 0 (0 to 1.2%) |
| Lifetime and borrowing | 5 of 227 | 2 (0.1 to 3.1%) |
| Can throw; `requires` | 0 of 319; 0 of 319 | 0; 0 |
| Preconditions: locks, flags, relation kind, row type | 31 of 319 | 8, 2.5% (1.1 to 4.9%) |
| **Rules with any error** | **36 of 319, 11.3%** | **10, 3.1%** (1.5 to 5.7%) |

- **Preconditions are the hard part**, for agents as for the analyzer. 34 of the 36 wrong rules were in `genam.h`, `tuptable.h` and `bufmgr.h`.
- **Agreement is not truth.** 12 errors were in both drafts, and 25 of the 36 came with "high confidence".
- **Refuters vary more than drafters**: 6 of 13 errors found by one, 16 of 17 by another, though both found all planted errors.
- All agents were the same family of model, so the rates after refutation are lower bounds.
- Drafting and refuting took about 3,300 tokens for each item. Only 1,186 functions a major are open now, not 10,000.

## 10. Work items

| ID | Work | Depends on | Accepted when |
|---|---|---|---|
| RULES-W1 | Format of contracts and answers, loader, precedence, error messages | BINDINGS-W4 | **done**: JSON lines, `contracts.jsonl` and `reviewed.jsonl` (2.3, 2.4), read and joined by `tool/rules`, with a test for each mistake |
| RULES-W2 | What becomes of each function, and answers that are out of date | RULES-W1, BINDINGS-W10 | **done**: `typed.txt` has each function as full, partial or left out, with a reason. An answer stops counting when the C type changes, and `reread` lists those whose C code changed (8.4) |
| RULES-W3 | Analyzer: call graph and "can throw", then the other facts. **Done** on macOS and on Linux x86-64, five majors each | none | F9 corrected and repeated for five majors with every skipped file explained; a planted throw is found |
| RULES-W4 | Class rules, and built-in functions with types | RULES-W1, RULES-W3, TYPES-W3 | **done otherwise**: inference in place of rules for classes of functions, and built-in functions by their SQL name with `cx.function` ([`calling.blood`](../../runtime/tests/src/calling.blood)) |
| RULES-W5 | Emit services, owned handles, access to fields | RULES-W1, BINDINGS-W6, RUNTIME-W5 | **done**: services `Transaction`, `Backend` and `Fields`, owned types, and `x.get()` for the fields. Section 6 says which rows are refused |
| RULES-W6 | Emit hooks and chain | RULES-W5, CODEGEN-W5 | **done**: a layer for each hook of five majors compiles and runs ([`hooks.blood`](../../tool/bindgen/tests/src/hooks.blood)); section 6 row 4 |
| RULES-W7 | Emit callback tables | RULES-W5, RUNTIME-W7 | **done** as layers: `X_table.fill` puts them into the struct, and a missing member is reported by its name |
| RULES-W8 | Which services exist at each entry | RULES-W1 | **done**: glue provides the services that the inferred contract allows; asking for another is refused (`service_wiring` in `refused.blood`). There is no table in a file |
| RULES-W9 | Drafting and refutation workflow, sampling | RULES-W2, RULES-W3 | **Done**: `analyze --reviewed` says where an answer and inference differ, `tool/rules` tests each answer, `reread` finds those that are out of date. Second readers checked 524 answers: 18 unsafe and 2 too strict, 3.8%, before their correction; P3 had 11.3% there. After it, 2 of 100 picked at random were unsafe and none too strict (8), so the target of under 2% is nearly met, by one reader's count |
| RULES-W10 | The rules themselves, all majors | RULES-W4, RULES-W7, RULES-W8, RULES-W9 | those that `contrib`, `src/pl` and `src/test/modules` use were read from C; the others say that they are inferred. **Done**: all 1,290 functions and 420 macros, in five majors |
| RULES-W11 | Generated contract tests | RULES-W5, TOOLING-11 | **dropped**: arguments that a program makes up test Postgres more than Aorta. The examples and the fault sweep run the wrappers |
| RULES-W13 | Infer contracts, with proved facts, habits of callers and guesses kept apart. **Done** for signatures on five majors, macOS and Linux x86-64. Callback contracts are in 4.4, and layers fulfill them (5.4), and what begins and must end is in 4.5. **What macOS and Linux x86-64 say is joined**, by what is safe on both (4.1) | RULES-W3 | [`refused.blood`](../../tool/bindgen/tests/programs/refused.blood) passes: a module generated from source alone compiles in five majors and refuses the misuses of section 6 that it covers |
| RULES-W12 | Reference documentation from contracts | RULES-W10 | **done** as `aorta show NAME`, in place of pages: the signature, the rules in words, what nobody checks, and a call |

## 11. Costs measured

| | Result (F8, 18.6 signatures, 484 services, 7,365 operations) |
|---|---|
| `pgapi` source | 2.9 MB |
| `blood check pgapi` | 2.3 to 2.8 s, 975 MB of memory |
| Release build of an extension using one operation | 1.4 s cold, 0.10 s unchanged, 0.25 s after an edit |
| Store size | 127 MB |
| In the finished library | one shim symbol |

Struct accessors, callback tables and documentation comments were not in that measurement. TOOLING-P9 covers the full set.

## 12. Risks

| Risk | Response |
|---|---|
| A wrong claim or rule makes a wrapper that lies | Core is the first test: a guess that it breaks is withdrawn (4.2). Of 74 sampled claims none accepted bad code, but half of 14 silences did (4.3), and 3 of 170 callback claims (4.4), so buffers, pages, slots and scans get two reviewers. The documentation says that its list of conditions may be incomplete |
| R14 is a large amount of review | Inference closes 85% of functions; agents get the rest, and `raw` is always available |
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
