# PGOOD

PostgreSQL extensions written in [Blood](https://blood-lang.org). 🩸

> [!NOTE]
> **PGOOD is being planned. There is no code to install or run yet.**

PGOOD aims to be for Blood what [pgrx](https://github.com/pgcentralfoundation/pgrx) is for Rust: a framework and a complete development environment for writing full-featured Postgres extensions.

## Goals

- **Bindings:** our own generator for the Postgres headers.
- **Direct access:** use Postgres pointers and call Postgres functions from your own Blood code.
- **Error handling:** Postgres errors and Blood failures cross the boundary safely in both directions.
- **Memory contexts:** allocate in, switch between and tie values to Postgres memory contexts.
- **Zero-copy types:** share data between Blood and Postgres types, including varlena and TOAST values, without needless copies.
- **SQL generation:** extension SQL comes from your Blood source.
- **Tooling:** create, run, test, package and upgrade an extension from one command-line tool.

The initial targets are Postgres 15 to 19 on macOS arm64 and Linux x86-64 and arm64.

## The plan

Design documents are in [`docs/plan`](docs/plan/). They are drafts and will change.

Blood itself is early pre-alpha, with no backward compatibility before 1.0, so PGOOD will be experimental for as long as Blood is.

## License

[PostgreSQL License](LICENSE).
