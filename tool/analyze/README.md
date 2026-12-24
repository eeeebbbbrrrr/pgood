# analyze

Reads the source of Postgres with clang and works out how each function must be used: who owns its result, what it borrows, what may be NULL, whether it raises errors, and what must be true before the call. It does the same for every hook and callback. The result is `rules/contracts.jsonl`, from which `bindgen` makes `pgapi`; see [sections 2.3 and 4 of the rules document](../../docs/plan/07-rules-and-pgapi.md#23-the-contracts-file). It runs when Aorta is developed, never on a user's machine.

```sh
cd tool && blood build analyze.main --release -o analyze.out
./analyze.out ~/pg/{15.19,15.20,16.15,16.16,17.11,17.12,18.6,18.7,19rc1,19.0} --macros ../rules/macros.txt -o ../rules/contracts.jsonl
./analyze.out ~/pg/18.6 --why table_open --evidence table_open
```

Each `TREE` is a source tree in which `./configure --enable-cassert` and `make` have run, with the server installed in a directory of it (`TREE/*/bin/pg_config`). Give all majors at once, because they settle each other's guesses. `rules/contracts.jsonl` holds on macOS arm64 and Linux x86-64: run it on Linux first, on trees that were built there, and then on the Mac with `--also` and the file from Linux. Several minors of one major become one contract that is safe on all of them; give the older first ([a new minor](../../docs/plan/07-rules-and-pgapi.md#84-a-new-minor)). Each function about which two minors differ gets a line.

| Option | Does |
|---|---|
| `-o FILE` | Writes what is known about all trees |
| `--evidence FUNCTION` | Prints what is known and what each caller does with the result |
| `--why FUNCTION` | Prints how it can throw |
| `--reviewed FILE` | Compares the answers in `rules/reviewed.jsonl` with what is known. Without a TREE it takes what is known from `-o FILE` |
| `--check` | Holds each claim against every call in core and contrib: kind, grade, function, calls, broken calls and where, separated by tabs |
| `--also FILE` | Contracts that `-o` wrote on another system. What `-o` writes now holds there too, and each function about which the systems differ gets a line |
| `--clang PATH`, `-j N` | The clang to use, and how many compilations at once |

```text
table_open: error
  src/backend/access/table/table.c:44: table_open calls relation_open
  src/backend/access/common/relation.c:61: relation_open calls errfinish
  src/backend/utils/error/elog.c:539: errfinish calls pg_re_throw
  src/backend/utils/error/elog.c:2013: pg_re_throw calls siglongjmp
```

It exits with 1 if a file of the server could not be compiled or a file was left out for a reason it does not know, and names the file. The same trees and compiler always give the same bytes.

## What the claims are worth

| Grade | Means |
|---|---|
| `proved` | It follows from the source. |
| `shown` | Most callers do it. It can be wrong. |
| `strict` | Nothing is known, so this is the choice that can only refuse good code. |

`open` lists what a person still has to decide. `notes` lists questions that do not keep the function out of `pgapi`; they stand above it as `OPEN`. **A claim with nothing open is still not the whole contract**: a demand that few callers show is missed, and nothing says so. Section 4.3 of the rules document has the measurements.

`throws` is `"no"` only if no path leads to a jump, to a function pointer, or to a function whose behavior is unknown. Its limits:

| Limit | Effect |
|---|---|
| A function pointer counts as able to throw, whatever it can point at | `pfree` is `"indirect"` |
| A `WARNING` goes through `errfinish`, as an `ERROR` does | a function that only warns is `"error"` |
| An error caught by `PG_TRY` still counts | the same |
| Code behind an option that this build lacks is not seen | analyze a build that has the ones that matter |

For a callback, `"not seen"` for a lock means that only the nearest callers were searched.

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
| `agree.blood`, `agree_callbacks.blood` | Settle guesses between versions. |
| `minors.blood` | Joins the minors of a major, and finds what an extension can link to in only one of them. |
| `api.blood` | Joins that with the C declarations and grades it. |
| `externals.blood` | What the C library and ICU can do. A function that is not listed counts as able to throw. |
| `explain.blood` | Prints how a function can throw. |
| `study.blood` | From trees to contracts: what `aorta` can call. |
| `main.blood` | The command line. |

## Tests

`blood test analyze`, in `tool/`, takes a few seconds. It includes the whole analyzer on [`corpus/`](corpus/), a small server in C whose contracts are known: `corpus/contracts.jsonl`. After a change that is meant to alter them, write them again and read the difference:

```sh
WRITE_CORPUS=$PWD/analyze/corpus/contracts.jsonl blood test analyze
```

Postgres's own source is read only on request, because each tree takes about 40 s. Name built trees as above:

```sh
PG_SOURCES="$HOME/pg/17.11 $HOME/pg/18.6" blood test 'analyze.real source has no hole, and gives known answers' --release --timeout 900
```

It fails if a file of the server was not read, or if a function that somebody has looked up in the source gets another answer. That the shipped contracts make types that accept correct code and refuse known mistakes is tested in [`tool/bindgen/tests`](../bindgen/tests/), which needs only installed servers.
