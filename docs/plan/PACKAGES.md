# Project outline

**Status: current.** One page showing every part of Aorta and how the parts fit. The specs agree with it. [PLAN.md](PLAN.md) says in what order they get built.

Blood's unit of code is a **package** (a crate, in Rust terms). A **workspace** groups packages. Aorta has two: `runtime/`, which ends up inside extensions, and `tool/`, which runs on the developer's machine.

## The whole repository

```text
runtime/                 linked into every extension
  aorta/                 the core, six things only: errors, SQL values, memory contexts, SQL generation, queries, settings
  testing/               what a test build adds: faults, and a check for what a test left behind
  tests/                 the tests of the runtime, an Aorta project like any other
  c/                     one small C helper that catches a Postgres error; no logic

(generated on the developer's machine, never committed)
  pgsys/                 raw Postgres: structs, constants, globals, functions
    src/pgapi.blood      the namespace `pgapi`: services, hooks and callback tables for all of Postgres

rules/                   data: core.txt, what the runtime needs; contracts.jsonl, what `analyze` found out; reviewed.jsonl, answers to what it leaves open; read.txt, digests of the C code that those were read from

tool/                    the `aorta` command; package.lock pins the Blood packages it uses
  base/                  files, running programs, where things are
  cli/                   commands, arguments, output; the package is named `aorta`
  project/               aorta.toml, build plan, generated workspace, caching
  postgres/              install, run and stop several Postgres versions
  headers/               read Postgres headers into a model
  analyze/               infer from Postgres's source how each function must be used: what it owns, borrows, needs and raises
  reread/                list the reviewed answers that are older than the C code of a source tree
  rules/                 what a contract is, and reading and writing rules/, and joining contracts with answers
  bindgen/               model + inferred contracts + rules -> pgsys, pgapi and C wrappers; `base/` holds pgsys's few hand-written types, `tests/` a project that runs over real bindings
  source/                read the author's Blood source and its @pg annotations
  schema/                annotations -> SQL, upgrade scripts, glue code
  link/                  compile and link the extension library
  testing/               in-server tests, SQL regression, benchmarks, fault injection
  index/                 what can be named, and what is known about each name
  lsp/                   editor support

templates/               what `aorta new` copies; each is a project that is tested like any other
examples/                complete extensions, tested on every major
docs/
```

## What exists

| Package | State |
|---|---|
| `tool/postgres` | Downloads and builds installs; runs test servers, and development servers with private images ([06](06-tooling-and-testing.md), section 5) |
| `tool/base`, `cli`, `project`, `link`, `testing` | `new`, `run`, `check`, `build`, `expand`, `install`, `package`, `test`, `doctor` and `clean`, on one cached build path ([06](06-tooling-and-testing.md), sections 6 and 8.7), and the commands of `tool/postgres` |
| `tool/schema` | From annotations to SQL and glue. `items.blood` reads the annotations, `script.blood` and its neighbours write the install script and the control file (04, section 8). `value.blood` is the table of built-in types, `own.blood` has the author's types, `settings.blood` and `settled.blood` the settings, `fields.blood` the pointers to the fields of an author's `@repr(C)` struct, `base.blood` how `@pg.type` is stored. `glue.blood` writes the entry point of a function, `named.blood` that of a function that Postgres finds by name, `state.blood` those of aggregates, `series.blood` and `trigger.blood` the rest. `readable.blood` lays the glue out for `aorta expand` |
| `tool/source` | Reads every annotation, gates and projection for all majors (06, section 4.4), with numbered mistakes |
| `tool/headers`, `bindgen` | Complete `pgsys` for five majors, and `pgapi` for all functions with a full contract, and services for hooks, callback tables and callbacks that are arguments (07, section 5.4). Finds the layers of an extension and writes what joins them to Postgres |
| `tool/macros` | A program that writes `rules/macros.txt`: the types of macros with arguments, as clang sees them in the source of five majors. `aorta` does not call it |
| `tool/analyze` | A library, and a program that writes `rules/contracts.jsonl` for five majors. `aorta` does not call it |
| `tool/reread` | A program that lists the answers in `rules/reviewed.jsonl` whose C code is different in a source tree. `aorta` does not call it |
| `tool/rules` | Contracts, and joining them with reviewed answers |
| `tool/release` | Not a package: scripts that make the archives which people install, the installer, and a trial of both in bare containers (06, section 12.4) |
| `runtime/c`, `runtime/aorta` | Errors, traps, messages, memory contexts, and values: numbers, dates and times, uuid, text, bytes, names, arrays, NULL; addresses (`inet.blood`); settings (`settings.blood`); calls of SQL functions by name (`call.blood`); queries (`query.blood`, `cursor.blood`, `prepared.blood`); builders for text, bytea and arrays; soft errors; and state that outlives a call (`Cache`, `Session`). It is compiled into `pgsys`, because generated wrappers return `aorta.Error`. A file `x_from16.blood` is only for 16 and later, `x_to15.blood` only for 15 and earlier. A file here cannot have the name of a generated one, such as `types` or `calls`: making the bindings fails then. `any.blood` is a value whose type the caller decides. `tuple.blood` is a row whose type is known only when it comes. `custom.blood`, `rows.blood`, `totals.blood`, `series.blood` and `trigger.blood` are what the glue of those annotations calls |
| `rules/` | `core.txt`: the macros and functions that the runtime itself needs. `contracts.jsonl`: the contracts of five majors, two minors of each. `reviewed.jsonl`: answers for 2,240 functions and macros, read from the C code. `instead.txt`: what a macro that is not bound is in Blood. `since.txt`: what each minor release added to the symbols of the server |
| `examples/` | One extension for each subject, each with tests: [the list](../../examples/README.md) |
| `docs/functions.md`, `docs/queries.md`, `docs/callbacks.md` | For authors: functions and which type to write; queries; hooks and callbacks |
| `tool/index` | Reads the names of the bindings, line by line because they are generated, and joins them with the contracts: `aorta show`, and docs/reference.md. In 0.1 s, once the bindings are there |
| `tool/lsp` | `aorta lsp`: mistakes from `aorta check`, names from `tool/index`. Tested in a session over pipes, in `tool/testing/live` |

New code goes into its package here from the first commit. If none fits, change this page first.

## What an extension uses

```text
   your extension  ──►  pgapi  ──►  aorta  ──►  pgsys  ──►  Postgres
          │                           ▲           ▲
          └───────────────────────────┴───────────┘
```

| Package | An author uses it for | Typical extension |
|---|---|---|
| `aorta` | SQL functions, types, errors, memory contexts, zero-copy data | always |
| `pgapi` | calling Postgres internals through types that refuse misuse; hooks; access methods; foreign data wrappers | often |
| `pgsys` | raw pointers and structs, when nothing else will do | rarely |

`pgapi` sits above `aorta` because its generated signatures use `aorta`'s errors and memory contexts. `aorta` calls the few Postgres functions it needs through `pgsys`.

`pgsys` and `pgapi` are generated for each Postgres install an extension builds against. The tool picks the right copy, so an author's source names only `aorta`, `pgapi` and `pgsys`.

## What gets generated for each extension

Building an extension also creates a **glue** package: the C entry points, `_PG_init`, and one exported function per annotated item. It lives under `.aorta/`, is never edited, and is not part of this repository.

## How the generator fits together

```text
Postgres headers ─► headers ─┐
Postgres source  ─► analyze ─┼─► bindgen ─► pgsys, pgapi, C wrappers (per Postgres install)
rules/           ─► rules   ─┘
```

The tool runs this itself, the first time it sees a Postgres install, and caches the result under a key of what can change it: the install with its version and flags, the rules, and Aorta itself. A debug server and a distribution's packages therefore never share bindings, and packaging always generates from the target's own headers.

`analyze` is the exception. It needs Postgres source, so it runs when Aorta is developed, and its findings ship as part of `rules/`.

We do not write a C preprocessor or parser. `clang` reads the headers and `bindgen` reads clang's output. Blood already needs clang, so this adds no dependency.

## Decided

| Question | Decision |
|---|---|
| Are `aorta` and `pgapi` one package or two? | Two namespaces. `pgapi` is generated and `aorta` is written by hand. Both are compiled in the generated package `pgsys`, because each names types of the others. |
| Is generated code committed or shipped? | No. Layouts depend on build flags and platform, so one copy cannot be right for everyone. This reverses an earlier decision (R15). |
| Do authors run bindgen? | Not by hand. The tool runs it when needed. |
| Is `bindgen` a separate command? | No, it is part of `aorta`. |
| Do we commit a list of each major's API? | Yes: `rules/contracts.jsonl` has every function of five majors, with its C type and its contract. |
| Who owns the rules and `pgapi`? | [07-rules-and-pgapi.md](07-rules-and-pgapi.md). |
| Is packaging done inside the target distribution? | Yes, in a container or on a machine for the target. Cross-packaging later. |

## Still open

| Question | Leaning |
|---|---|
| Names: `pgsys`, `pgapi`, `aorta`. | Open. `pg` is taken by Blood's own Postgres client. |

## Not proven yet

- Inference of every page lock a function needs (07, RULES-P8).
- That the stricter drafting workflow brings errors under 2%. The first trial reached 3.1% (07, RULES-P3), and 2 of 100 answers were unsafe in the last sample (07, section 8).
