# analyze

Reads the source of one Postgres version with clang and writes facts about each of its functions. The rules in `rules/` are checked against these facts; see [section 4 of the rules document](../../docs/plan/07-rules-and-pgapi.md#4-what-the-analyzer-derives). It runs when PGOOD is developed, never on a user's machine.

```sh
cd tool/analyze && blood build analyze.main -o ./analyze
./analyze ~/src/postgresql-18.6 -o facts.jsonl     # a tree in which ./configure and make have run
./analyze ~/src/postgresql-18.6 --why table_open   # how can this throw?
```

```text
table_open: error
  src/backend/access/table/table.c:44: table_open calls relation_open
  src/backend/access/common/relation.c:61: relation_open calls errfinish
  src/backend/utils/error/elog.c:539: errfinish calls pg_re_throw
  src/backend/utils/error/elog.c:2013: pg_re_throw calls siglongjmp
```

It has run with Apple clang 17 on macOS and clang 19 on Linux, on 15 to 19. It exits with 1 if a file of the server could not be compiled or a file was left out for a reason it does not know, and names the file.

## The output

One JSON object a line: a header, then each file that was not analyzed on its own and why, then each function that other files can call, sorted by name. `--all` adds static functions and `--calls` adds what each function calls. The same tree and compiler always give the same bytes. `Fact` in [`src/facts.blood`](src/facts.blood) documents every key.

**`throws` is the only fact that proves anything, and only when it is `"no"`.** Then no path leads to a jump, to a function pointer, or to a function whose behavior is unknown. Every other value means that the caller must be ready for an error. The other keys are evidence for a person or a draft: present means "seen in the source", absent means "not seen".

| Limit | Effect |
|---|---|
| A function pointer counts as able to throw, whatever it can point at | `pfree` is `"indirect"` |
| A `WARNING` goes through `errfinish`, as an `ERROR` does | a function that only warns is `"error"` |
| An error caught by `PG_TRY` still counts | the same |
| Code behind an option that this build lacks is not seen | the header line lists the options; analyze a build that has the ones that matter |
| Assertions are in the facts only if the build has them | use `--enable-cassert` |
| `returns_null` looks at one function at a time | "NULL if this argument is NULL" is reported for callers that never pass NULL |

## Claims: what a Blood signature can say

```sh
./analyze TREE --declarations index.txt --claims 18.jsonl                            # index.txt comes from bindgen
./analyze TREE --declarations index.txt --claims 18.jsonl --check                    # hold each claim against every call in core
./analyze TREE --declarations index.txt --with 17.jsonl --with 19.jsonl --header access/table.h --blood table.blood
./analyze TREE --evidence table_open                                                 # what each caller does with the result
```

One JSON object for each function in the server headers: who owns the result, what it borrows from, what may be NULL, which arguments the call ends or keeps, which lock an argument needs, which outputs count only after a yes, whether it needs a transaction, and whether it begins something that another function must end. `Claim` in [`src/api.blood`](src/api.blood) documents every key.

| Grade | Means |
|---|---|
| `proved` | It follows from the source. |
| `shown` | Most callers do it. It can be wrong. |
| `strict` | Nothing is known, so this is the choice that can only refuse good code. |

`open` lists what a person still has to decide. `notes` lists questions that do not keep the function out of the module; they stand above it as `OPEN`. **A claim with nothing open is still not the whole contract**: a demand that few callers show is missed, and nothing says so. Section 4.3 of the rules document has the measurements.

## Callbacks: what Postgres guarantees when it calls an extension

```sh
./analyze TREE --declarations index.txt --callbacks 18.cb --check                   # and hold it against core's own callbacks
./analyze TREE --declarations index.txt --with-callbacks 17.cb --blood hooks.blood \
    --header executor/executor.h --implement ExecutorStart_hook=OnStart --implement IndexAmRoutine=MyIndex:amgettuple \
    --implement 'table_index_build_scan(callback)=OnRow:Count'
```

One JSON object for each hook variable, function pointer in a struct and parameter that is a function. `--implement` writes a Blood service with the contract and the functions through which Postgres calls it. The author writes the named layer of that service, and it does not compile if it breaks the contract. For a table, name the optional members after the colon; for a parameter, name the type of the state that goes with the function. What is open stands in the service as `OPEN`. The index must have the `var`, `typedef` and four-column `field` lines of bindgen. `"not seen"` for a lock means that only the nearest callers were searched. Section 4.4 of the rules document has the measurements.

`--with` settles guesses with the claims about other versions. Give it files made without `--with`. `--check` prints kind, grade, function, calls, broken calls and where they are, separated by tabs.

## How it works

| File | Does |
|---|---|
| `tree.blood` | Picks the files. The build's own lists of objects say what is in the server, and `make -n` says how each file is compiled. |
| `ir.blood` | Reads one line of LLVM IR: a call and its arguments, a string, a source position. |
| `body.blood` | Follows a pointer back through one function, and the tests it passed on the way. |
| `graph.blood` | Joins all files into one call graph and spreads each fact through it. |
| `flow.blood` | Follows one function's values: where a result comes from, what happens to a call's result on each path. |
| `contract.blood` | Spreads ownership, NULL, lifetime and state through the call graph, and counts what callers do. |
| `trace.blood`, `state.blood` | Follow a value through one function in order, and what state it is in at each call. |
| `habits.blood` | Finds functions that switch a lock on and off, what must be locked or filled, and what runs without a transaction. |
| `pairs.blood` | Finds functions that begin something and those that end it, from what each does to global memory and from what callers do between. |
| `check.blood` | Holds claims against every call in core, and withdraws guesses that it contradicts. |
| `linked.blood` | Finds which functions a call through a pointer can reach, through members, globals and arguments. |
| `callbacks.blood` | Works out the contract of each callback from its calls and its implementations. |
| `implement.blood` | Settles callbacks between versions and writes their Blood entries. |
| `agree.blood` | Settles guesses between versions. |
| `api.blood` | Joins that with the C declarations and grades it. |
| `emit.blood` | Writes a Blood module from the claims. |
| `externals.blood` | What the C library and ICU can do. A function that is not listed counts as able to throw. |
| `facts.blood`, `main.blood` | Output and the command line. |

`blood test` runs the tests. [`probes/rules`](../../probes/rules/) checks the whole program on a small C server with known answers, and on real source.
