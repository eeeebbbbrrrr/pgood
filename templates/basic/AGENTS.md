# Working on my_extension

A PostgreSQL extension in Blood. `pgood` does everything: never call `blood`, a C compiler or `initdb` yourself.
`blood test` and `blood check` cannot work here ("`pgsys` is not a workspace member"): `pgsys` is Postgres's C API, which pgood
makes for each major.

## The loop

    pgood check                     # mistakes in all of the code, with file:line:column
    pgood test                      # all tests on the default major; `pgood test all` on every major
    pgood test NAME                 # tests whose name contains NAME
    pgood regress                   # SQL files in tests/regress/sql, compared with their output; `--accept` after you have read it
    pgood bench                     # times of `@pg.bench` functions; `--save NAME`, and after a change `--compare NAME`
    pgood run -c "select greet('you')"    # build, create the extension, run SQL, leave
    pgood expand                    # the SQL script made from the source
    pgood show NAME                 # how to use a function, type or constant of Postgres or pgood; a part of a name lists
    pgood show pgood                # all that pgood itself offers, and all annotations, a line for each

- Add `--json` to `show`, `check`, `build`, `run`, `expand`, `install` or `upgrade` for one JSON object per line. Mistakes have the event `fault`.
- Exit codes: 0 done, 1 your code or a test failed, 2 wrong usage or pgood.toml, 3 something is not installed, 4 a bug in pgood.
- `pgood build` and `pgood run` look only at code that SQL can reach. `pgood check` looks at all of it.
- `pgood run` creates the extension again when its SQL has changed. Then its own tables start empty; yours stay, unless they use
  something of the extension: then it says so and changes nothing. `--fresh` empties the database.
- `pgood connect -- -f file.sql` hands psql its own arguments.
- Hooks work only in sessions that have loaded the library. To load it in every session, write in `pgood.toml` under `[run]`:
  `conf = { session_preload_libraries = "my_extension" }`.
- The server belongs to this checkout. `pgood status` shows it, `pgood stop` stops it.

## The code

- `src/*.blood` is the source, `pgood.toml` the extension and the majors it is for. `.pgood/` is generated: never edit it.
- `@pg.fn` makes a function callable from SQL. Its `///` comment becomes `COMMENT ON FUNCTION`. Options include
  `immutable`, `stable`, `parallel_safe`, `name: "sql_name"` and `requires: [other_function]`.
- An error for the user: put `fails { pgood.Error }` in the signature, then
  `fail pgood.Error.new(pgsys.ERRCODE_INVALID_PARAMETER_VALUE, "what is wrong")`, or with more to say `fail pgood.Error { state: .., message: .., hint: ".." }`. Do not use `assert` or a trap for that.
- SQL of your own: `@pg.sql(name: "tables", """ CREATE TABLE .. """)` or `@pg.sql_file("sql/tables.sql")` at the top level.
- Code for some majors only: `@pg.only(min: 17)` in front of a function, a statement or a field.
- A value that stays for the session: a parameter `mut m: pgood.Session<T>` (or `pgood.Cache<T>`, for the query) and `m.get() { .. }`.
- Code at the start of the library: `@pg.init`. Going on after a caught error takes `pgood.recover(e)?` and a subtransaction.
- A setting, a query through SPI, an aggregate, an error with DETAIL and HINT, a cached lookup: copy from
  https://github.com/eeeebbbbrrrr/pgood/blob/main/docs/recipes.md. All of it is tested.
- If you can use a language server, start `pgood lsp`: mistakes in unsaved text, completion, signatures and definitions.
- Before you call something of Postgres, ask `pgood show NAME`. Do not search `.pgood/`: it has 100,000 lines.
- `pgapi` has Postgres's functions with their rules in the types: what must be closed, what can be NULL, what needs a
  transaction. Prefer it. `pgsys` has all of the C API, with C's pointers and no rules. To call either, add
  `ffi: Ffi {}` to `package.blood`: without it, no code of the package can follow a raw pointer, so it is not there from the
  start. `pgood show NAME` ends its example call with the `needs` and `fails` that the function takes.

## Tests

- `test "what is true" { assert .. }` for code that needs no Postgres. Prefer these: they are the fastest.
  Blood's `verify` is there for them: `verify.property` for made-up values, and a model to try every order in which sessions can act.
- `@pg.test pub fn what_is_true() { .. }` runs inside a server, in a transaction that is rolled back.
  `@pg.test(error: "message")` passes if an error with this text is raised.
- `@pg.test(isolated)` is not rolled back and has a server of its own. Use it for a worker, `NOTIFY`, or what needs two sessions:
  with `needs { pgood.testing.Sessions }`, `let s = pgood.testing.session()?` and then `s.run(..)?`, `.value`, `.until("select ..")?`.
- `conf: "shared_preload_libraries=my_extension"` gives a test a server with that setting.
- With `needs { pgood.testing.Server } fails { pgood.Error }` a test can use SQL as a user does:
  `pgood.testing.Server.run("create table t (n int)")?`, `.value("select f(1)")?` for one value as text, `.rows(..)?` for all,
  `.error(..)?` for the error of a statement and `.plan(..)?` for what `EXPLAIN` says.
- A failed `assert a == b` shows both sides if their type has `Show`.

## Releases

- `pgood release` records the version in `sql/released/`. Never edit what is there.
- After that, a change to the SQL needs a higher `version` in `pgood.toml` and an upgrade script, `sql/my_extension--OLD--NEW.sql`.
  `pgood upgrade` writes it and proves it in a server. Lines with `-- DECIDE:` are for a person: they are about users' data.
  Never remove one without an answer. `pgood test` runs the script from then on.

## Done

- A change is done when `pgood check all` and `pgood test all` both exit with 0.
