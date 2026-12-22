# Project outline

**Status: proposal, open for discussion.** One page showing every part of PGOOD and how the parts fit. Where it differs from the draft specs (00 section 2, 06 section 4.2), this page is newer; the differences are listed at the end.

Blood's unit of code is a **package** (a crate, in Rust terms). A **workspace** groups packages. PGOOD has two: `runtime/`, which ends up inside extensions, and `tool/`, which runs on the developer's machine.

## The whole repository

```text
runtime/                 linked into every extension
  pgsys/                 generated   raw Postgres: structs, constants, globals, functions
  pgood/                 hand        the core: errors, memory contexts, datums, varlena, TOAST, SPI
  pgapi/                 generated   services, hooks and callback tables for all of Postgres
  c/                     hand        the few hundred lines of C that catch Postgres errors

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

`pgsys` and `pgapi` have one generated variant per Postgres major. The tool picks the right one, so an author's source names only `pgood`, `pgapi` and `pgsys`.

## What gets generated for each extension

Building an extension also creates a **glue** package: the C entry points, `_PG_init`, and one exported function per annotated item. It lives under `.pgood/`, is never edited, and is not part of this repository.

## How the generator fits together

```text
Postgres headers ─► headers ─┐
Postgres source  ─► analyze ─┼─► bindgen ─► pgsys, pgapi, C shims   (per major)
rules/           ─► rules   ─┘
```

This runs when PGOOD is developed, and its output ships with each release. Authors run it only for a Postgres fork or extra headers.

## Decided

| Question | Decision |
|---|---|
| Are `pgood` and `pgapi` one package or two? | Two. Generated and hand-written code stay apart. |
| Is generated code committed? | Yes. Each Postgres release shows up as a reviewable diff. |
| Do authors run bindgen? | No, unless they target a Postgres fork or need extra headers. PGOOD ships the generated packages. |

## Still open

| Question | Leaning |
|---|---|
| Is `bindgen` a separate command or part of `pgood`? | Part of `pgood`. |
| Names: `pgsys`, `pgapi`, `pgood`. | Open. `pg` is taken by Blood's own Postgres client. |

## Not proven yet

- Build time with real Postgres signatures and structs, and whether an unchanged `pgapi` is cached between builds. A synthetic one of the same size built in about 5 seconds, and its unused parts dropped out of the library ([PROBES.md](PROBES.md), P5).
- How the C source analysis is done. It needs a real C parser; driving `clang` is the likely route.

## Changes from the draft specs

- `pgapi`, `rules/`, `tool/headers`, `tool/analyze` and `tool/rules` are new (R11, R13, R14).
- The hand-designed wrappers in spec 05 become output of the generator wherever they can.
- `pgood.Backend`, the single bundle in 00 section 5, gives way to generated services.
