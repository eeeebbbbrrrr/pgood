# Documentation

## To write an extension

| Read | When you want to |
|---|---|
| [Installing PGOOD](install.md) | set up a machine, update, or remove it |
| [Your first extension](tutorial.md) | learn it, with a function, a type, a set, a hook, tests and a package. No Blood needed before |
| [Functions and their types](functions.md) | know which Blood type stands for which SQL type; NULL, arrays, text, `jsonb` |
| [Hooks and callbacks](callbacks.md) | have Postgres call your code: planner, executor, index access methods, transactions |
| [Queries](queries.md) | ask the database from a function, and write to it |
| [Working with the server](server.md) | write SQL of your own, run code at start, keep values between calls, go on after an error |
| [Tests](testing.md) | test it, also with commits, workers and more than one session |
| [Recipes](recipes.md) | copy a setting, a query with typed results, an aggregate, an error with a hint, a cached lookup |
| [Reference](reference.md) | see all that `pgood` itself offers, and all annotations, a line for each |
| [Editors](editors.md) | see mistakes and names in Neovim, VS Code or another editor |
| [Releases and upgrades](upgrades.md) | give those who have an old version a way to the new one |
| [Examples](../examples/README.md) | copy something that works. One for each kind of thing, and a large one |
| [The `pgood` command](../tool/cli/README.md) | look up a command, `pgood.toml`, or how packages work |

What the documents do not say, the tool does: `pgood --help` and `pgood COMMAND --help`, `pgood expand` for the SQL and the glue made from your source, and `pgood doctor` when something is missing.

**What can I call, and how?** `pgood show table_open` prints the signature, the rules in words, what nobody checks, and a call. A part of a name, as in `pgood show syscache`, lists what there is, and `pgood show pgood` prints the [reference](reference.md). It knows Postgres's functions, types and constants for your major, and those of pgood. For a C macro that pgood does not have, such as `PG_GETARG_INT32` or `ereport`, it says what to write in Blood.

**Agents:** a new project has an `AGENTS.md` with the commands, the exit codes and the rules of the code. `show`, `check`, `build`, `run`, `expand`, `install` and `upgrade` take `--json`.

## How PGOOD is made

Start with the [outline](plan/PACKAGES.md), one page on all parts, and the [plan](plan/PLAN.md), which says what is done and what is not. Then the one that you need:

| Document | Answers |
|---|---|
| [Requirements](plan/REQUIREMENTS.md) | what the maintainer asked for |
| [00 Architecture](plan/00-architecture.md) | what all parts share: errors, lifetimes, effects, versions |
| [01 Bindings](plan/01-bindings.md) | how `pgsys` is made from Postgres's headers |
| [02 Runtime and safety](plan/02-runtime-safety.md) | how errors and traps cross between C and Blood; memory contexts |
| [03 Types and calls](plan/03-types-and-calls.md) | how values cross, and what each crossing copies |
| [04 Code generation and schema](plan/04-codegen-and-schema.md) | the annotations, the SQL and the glue made from them |
| [05 Postgres API](plan/05-postgres-api.md) | safe APIs for queries, settings, workers and more; much of it for the next version |
| [06 Tooling and testing](plan/06-tooling-and-testing.md) | the `pgood` command, servers, tests, packages, releases |
| [07 Rules and pgapi](plan/07-rules-and-pgapi.md) | how Postgres's rules are found in its source and put into types |
| [08 bloodstore](plan/08-bloodstore.md) | the extension that proves it, and how fast it is |
| [90 Review](plan/90-review.md) | what a hostile reader found in the design, and what was done about it |
| [Probes](plan/PROBES.md) | what small programs showed about Blood and Postgres |

To change something, read [`AGENTS.md`](../AGENTS.md) first.
