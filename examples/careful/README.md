# careful

Refuses `UPDATE` and `DELETE` without `WHERE`, which are usually a mistake, also inside `WITH`. Someone who means it writes `WHERE true`. It has no SQL functions: it looks at each statement before Postgres plans it.

```text
create table t as select n from generate_series(1, 3) n;

delete from t;
ERROR:  this changes every row: add a WHERE clause, or WHERE true if you mean it

with gone as (delete from t returning n) select count(*) from gone;
ERROR:  this changes every row: add a WHERE clause, or WHERE true if you mean it

delete from t where n > 2;
DELETE 1

update t set n = 0 where true;
UPDATE 2
```

## What it shows

About Aorta:

- **Hooks.** `pub layer Careful: pgapi.planner_hook` is all it takes. Aorta writes the C function that Postgres calls and installs it. [More about hooks](../../docs/callbacks.md).
- **A hook cannot forget the others.** `h.next(cx)?` runs the hook that was there before, or Postgres's own planner. Calling it twice does not compile. The hook must return a plan, and this is where one comes from, so it cannot be left out by mistake.
- **Postgres's own structs and lists.** The statement is Postgres's `Query`. `list_length` and `list_nth` from Postgres's headers walk its `WITH` list, and `check` calls itself for each statement in it. Following a pointer inside a struct needs `pgsys.Raw`, because nothing says how long it is good.
- **Loading a library in every session.** Nothing in SQL would load this one, so `aorta.toml` sets `session_preload_libraries` for the development server. On a server of your own, set it in `postgresql.conf`.

About [Blood](https://blood-lang.org):

- **Services and layers.** `planner_hook` is a service, and `Careful` is a layer that provides it. `needs` lists what the code may use.
- **`move`.** `h.next` uses `h` up, and the compiler knows that it is gone.
- **`fails`.** Errors are in the signature. `fail` raises one, and it arrives in SQL with its SQLSTATE.

## Before you start

You need `aorta` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
aorta init 18
```

## Run it

```sh
cd examples/careful
aorta run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
aorta run -c "create temp table t as select 1 as n; delete from t"  # one statement, without psql
aorta run 17                                                        # on another major, after `aorta init 17`
aorta stop                                                          # stop the server
```

## Test it

```sh
aorta test
```

This runs the tests at the end of the source file: those marked `test` without a server, and those marked `@pg.test` in a server that is made for the run and removed after it. The development server is not touched.

```sh
aorta test condition  # only tests with "condition" in their name
aorta test all        # on Postgres 15 to 19, after `aorta init all`
aorta test --release  # with the build that `aorta install` makes
```
