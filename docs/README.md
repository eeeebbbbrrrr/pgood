# Documentation

## To write an extension

| Read | When you want to |
|---|---|
| [Installing Aorta](install.md) | set up a machine, update, or remove it |
| [Your first extension](tutorial.md) | learn it, with a function, a type, a set, a hook, tests and a package. No Blood needed before |
| [Functions and their types](functions.md) | know which Blood type stands for which SQL type; NULL, arrays, text, `jsonb` |
| [Hooks and callbacks](callbacks.md) | have Postgres call your code: planner, executor, index access methods, transactions |
| [Queries](queries.md) | ask the database from a function, and write to it |
| [Working with the server](server.md) | write SQL of your own, run code at start, keep values between calls, go on after an error |
| [Tests](testing.md) | test it, also with commits, workers and more than one session |
| [Recipes](recipes.md) | copy a setting, a query with typed results, an aggregate, an error with a hint, a cached lookup |
| [Reference](reference.md) | see all that `aorta` itself offers, and all annotations, a line for each |
| [Editors](editors.md) | see mistakes and names in Neovim, VS Code or another editor |
| [Releases and upgrades](upgrades.md) | give those who have an old version a way to the new one |
| [Examples](../examples/README.md) | copy something that works. One for each kind of thing, and a large one |
| [The `aorta` command](../tool/cli/README.md) | look up a command, `aorta.toml`, or how packages work |

What the documents do not say, the tool does: `aorta --help` and `aorta COMMAND --help`, `aorta expand` for the SQL and the glue made from your source, and `aorta doctor` when something is missing.

**What can I call, and how?** `aorta show table_open` prints the signature, the rules in words, what nobody checks, and a call. A part of a name, as in `aorta show syscache`, lists what there is, and `aorta show aorta` prints the [reference](reference.md). It knows Postgres's functions, types and constants for your major, and those of aorta. For a C macro that aorta does not have, such as `PG_GETARG_INT32` or `ereport`, it says what to write in Blood.

**Agents:** a new project has an `AGENTS.md` with the commands, the exit codes and the rules of the code. `show`, `check`, `build`, `run`, `expand`, `install` and `upgrade` take `--json`.

## To change Aorta

[`AGENTS.md`](../AGENTS.md) has the parts, the rules of the design and how to test. [`rules/SKILL.md`](../rules/SKILL.md) is how Postgres's rules are read from its source. Each tool has a `README.md`.
