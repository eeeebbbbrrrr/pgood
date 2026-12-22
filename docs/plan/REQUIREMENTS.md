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

Scope for now: planning only, no framework code.

C is not excluded by R10. Some is unavoidable, because catching a Postgres `ERROR` needs `sigsetjmp` in a C frame. It should be generated where possible and kept small.
