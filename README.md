# PGOOD

PostgreSQL extensions written in [Blood](https://blood-lang.org). 🩸

> [!NOTE]
> **This is early.** `pgood new`, `run`, `test`, `install` and `package` work for functions, sets, aggregates, triggers, operators, casts, [types](docs/functions.md) of your own, SQL of your own, and [hooks and callbacks](docs/callbacks.md). There is no API for background workers and SPI yet; Postgres's own functions for them can be called. [Try it](tool/cli/README.md) by building the tool from this repository.

PGOOD aims to be for Blood what [pgrx](https://github.com/pgcentralfoundation/pgrx) is for Rust: a framework and a complete development environment for writing full-featured Postgres extensions.

## Examples

[`examples`](examples/) has complete extensions, from an enum to a map type like `hstore`. Each README says what the example shows and how to run it.

## The idea

Postgres's internal C functions come with rules that C cannot express: this result must be closed, that pointer dies with its memory context, this call needs a transaction. PGOOD reads Postgres's own source to learn those rules, then generates Blood code that states them in its types. **Breaking a rule becomes a compile error**, as far as Blood's types can express it. There are no runtime checks for misuse, and no logic hidden in C.

## Goals

- **Bindings:** our own generator, which learns from Postgres's headers and source.
- **Direct access:** use Postgres pointers and call Postgres functions from your own Blood code.
- **Error handling:** Postgres errors and Blood failures cross the boundary safely in both directions.
- **Memory contexts:** allocate in, switch between and tie values to Postgres memory contexts.
- **Zero-copy types:** share data between Blood and Postgres types, including varlena and TOAST values, without needless copies.
- **SQL generation:** extension SQL comes from your Blood source.
- **Tooling:** create, run, test, package and upgrade an extension from one command-line tool.

The initial targets are Postgres 15 to 19 on macOS arm64 and Linux x86-64 and arm64.

## The plan

Design documents are in [`docs/plan`](docs/plan/). Start with [`PLAN.md`](docs/plan/PLAN.md). They still change as experiments settle questions.

Blood itself is early pre-alpha, with no backward compatibility before 1.0, so PGOOD will be experimental for as long as Blood is.

## License

[PostgreSQL License](LICENSE).
