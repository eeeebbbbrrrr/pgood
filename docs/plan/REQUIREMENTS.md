# Requirements

Set by the maintainer. Every other document serves these; `PLAN.md` traces each one to specs, work items and milestones.

| ID | Requirement |
|---|---|
| R1 | **Bindgen.** Our own generator for the Postgres headers. |
| R2 | **Schema generation.** Extension SQL comes from Blood source. |
| R3 | **Postgres error handling**, correct in both directions. |
| R4 | **Direct access.** Extension authors can use Postgres pointers and call Postgres functions from their own Blood code, not only through safe wrappers. |
| R5 | **Memory contexts.** Ergonomic interoperability: allocate in, switch, create and reset contexts, tie values to them, and move data between Blood-owned and palloc memory. |
| R6 | **Zero-copy types.** Higher-level abstractions that share data between Blood and Postgres types in both directions, including varlena and TOAST. |
| R7 | **A complete development environment** in the spirit of cargo-pgrx, able to support full-fledged extensions. |
| R8 | **Multiple Postgres versions**, both in the development environment and in extension code. One source tree supports several majors. |
| R9 | **The command-line tool is written in Blood.** |
| R10 | **No Rust in this project.** |
| R11 | **Extension points.** Proper Blood support for hooks and for tables of callbacks: planner and executor hooks, index access methods, table access methods and the like. Neither one catch-all service nor a general read/write split describes this API surface. |
| R12 | **Schema descriptions.** Authors can fully describe what they export to SQL: the equivalents of pgrx's `#[pg_extern]`, `#[pg_operator]`, `#[pg_cast]`, `#[pg_aggregate]`, `#[pg_trigger]`, the type and operator class derives, and custom SQL. |
| R13 | **Generated, not hand-maintained.** Bindings and wrappers for Postgres's internal APIs, including hooks and callback tables, are generated from the headers for every supported major. No hand-written Blood that tracks those APIs version by version. |
| R14 | **Complete coverage up front.** The rules that describe Postgres's internal APIs to the generator cover the whole surface before the first release, not a popular subset: every function, struct, global, hook and callback in the server headers of every supported major. Each has a recorded verdict with evidence. "Raw only, because ..." is a valid verdict; "not looked at" is not, and the build reports any that remain. |
| R15 | **Bindings are generated on demand** from the headers of the Postgres being built against, not shipped. Developers work against a debug build; packaging uses the server headers of the target distribution. |
| R16 | **Parallel work.** Several people or agents can develop and test the same extension at the same time on one machine, without sharing ports, servers, data or installed files. |

Scope for now: planning only, no framework code.

C is not excluded by R10. Some is unavoidable, because catching a Postgres `ERROR` needs `sigsetjmp` in a C frame. It should be generated where possible and kept small.
