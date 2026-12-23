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

It has run with Apple clang 17 on macOS, not yet on Linux. It exits with 1 if a file of the server could not be compiled or a file was left out for a reason it does not know, and names the file.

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

## How it works

| File | Does |
|---|---|
| `tree.blood` | Picks the files. The build's own lists of objects say what is in the server. |
| `ir.blood` | Reads one line of LLVM IR: a call and its arguments, a string, a source position. |
| `body.blood` | Follows a pointer back through one function, and the tests it passed on the way. |
| `graph.blood` | Joins all files into one call graph and spreads each fact through it. |
| `externals.blood` | What the C library and ICU can do. A function that is not listed counts as able to throw. |
| `facts.blood`, `main.blood` | Output and the command line. |

`blood test` runs the tests. [`probes/rules`](../../probes/rules/) checks the whole program on a small C server with known answers, and on real source.
