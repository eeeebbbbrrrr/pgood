# Project outline

**Status: proposal, open for discussion.** One page showing every part of PGOOD and how the parts fit. Where it differs from the draft specs (00 section 2, 06 section 4.2), this page is newer; the differences are listed at the end.

Blood's unit of code is a **package** (a crate, in Rust terms). A **workspace** groups packages. PGOOD has two: `runtime/`, which ends up inside extensions, and `tool/`, which runs on the developer's machine.

## The whole repository

```text
runtime/                 linked into every extension
  pgood/                 the core: errors, memory contexts, datums, varlena, TOAST, SPI
  c/                     the few hundred lines of C that catch Postgres errors

(generated on the developer's machine, never committed)
  pgsys/                 raw Postgres: structs, constants, globals, functions
  pgapi/                 services, hooks and callback tables for all of Postgres

rules/                   data        what the headers do not say, with evidence

tool/                    the `pgood` command
  cli/                   commands, arguments, output
  project/               pgood.toml, build plan, generated workspace, caching
  postgres/              install, run and stop several Postgres versions
  headers/               read Postgres headers into a model
  analyze/               read Postgres C source: what can raise an error, what calls what
  rules/                 load, check and report on the rules
  bindgen/               model + rules -> pgsys, pgapi and C shims
  source/                read the author's Blood source and its @pg annotations
  schema/                annotations -> SQL, upgrade scripts, glue code
  link/                  compile and link the extension library
  testing/               in-server tests, SQL regression, benchmarks, fault injection
  lsp/                   editor support
  vendor/                pinned copies of Blood packages we use

examples/                complete extensions, tested on every major
probes/                  evidence for design assumptions
docs/
```

## What an extension uses

```text
   your extension  ──►  pgapi  ──►  pgood  ──►  pgsys  ──►  Postgres
          │                           ▲           ▲
          └───────────────────────────┴───────────┘
```

| Package | An author uses it for | Typical extension |
|---|---|---|
| `pgood` | SQL functions, types, errors, memory contexts, SPI, zero-copy data | always |
| `pgapi` | calling Postgres internals with errors handled; hooks; access methods; foreign data wrappers | often |
| `pgsys` | raw pointers and structs, when nothing else will do | rarely |

`pgapi` sits above `pgood` because its generated signatures use `pgood`'s errors and memory contexts. `pgood` calls the few Postgres functions it needs through `pgsys`.

`pgsys` and `pgapi` are generated for each Postgres install an extension builds against. The tool picks the right copy, so an author's source names only `pgood`, `pgapi` and `pgsys`.

## What gets generated for each extension

Building an extension also creates a **glue** package: the C entry points, `_PG_init`, and one exported function per annotated item. It lives under `.pgood/`, is never edited, and is not part of this repository.

## How the generator fits together

```text
Postgres headers ─► headers ─┐
Postgres source  ─► analyze ─┼─► bindgen ─► pgsys, pgapi, C shims   (per Postgres install)
rules/           ─► rules   ─┘
```

The tool runs this itself, the first time it sees a Postgres install, and caches the result under a fingerprint of everything that can change it: the headers, build flags, target platform, compiler, rules and PGOOD version. A debug server and a distribution's packages therefore never share bindings, and packaging always generates from the target's own headers.

`analyze` is the exception. It needs Postgres source, so it runs when PGOOD is developed, and its findings ship as part of `rules/`.

We do not write a C preprocessor or parser. `clang` reads the headers and `bindgen` reads clang's output. Blood already needs clang, so this adds no dependency.

## Decided

| Question | Decision |
|---|---|
| Are `pgood` and `pgapi` one package or two? | Two. Generated and hand-written code stay apart. |
| Is generated code committed or shipped? | No. Layouts depend on build flags and platform, so one copy cannot be right for everyone. This reverses an earlier decision. |
| Do authors run bindgen? | Not by hand. The tool runs it when needed. Forks and extra headers work the same way, through configuration. |

## Still open

| Question | Leaning |
|---|---|
| Is packaging done inside the target distribution, or cross-compiled? | Inside a container or machine for the target first. Cross-compiling later. |
| Do we commit a compact list of each major's API, for review only? | Yes. It shows what each Postgres release changed without being used in a build. |
| Is `bindgen` a separate command or part of `pgood`? | Part of `pgood`. |
| Names: `pgsys`, `pgapi`, `pgood`. | Open. `pg` is taken by Blood's own Postgres client. |

## Not proven yet

- Build time with real Postgres signatures and structs, and whether an unchanged `pgapi` is cached between builds. A synthetic one of the same size built in about 5 seconds, and its unused parts dropped out of the library ([PROBES.md](PROBES.md), P5).
- How the C source analysis is done. It needs a real C parser; driving `clang` is the likely route.

## Changes from the draft specs

- `pgapi`, `rules/`, `tool/headers`, `tool/analyze` and `tool/rules` are new (R11, R13, R14).
- The hand-designed wrappers in spec 05 become output of the generator wherever they can.
- `pgood.Backend`, the single bundle in 00 section 5, gives way to generated services.
