# given

Foreign tables whose rows are written in their definition: a small table of constants that belongs to the schema and not to the data. It is a foreign data wrapper, the part of Postgres that lets a query read something that is not a table. Yours would read a file or ask another service in the same places.

```text
create foreign table city (name text, people int) server given options (rows '
  Oslo     | 709000
  Rome     | 2750000
  Atlantis |
');

select * from city where people > 1000000;
 name | people  
------+---------
 Rome | 2750000

select a.name, b.name as larger from city a join city b on a.people < b.people;
 name | larger 
------+--------
 Oslo | Rome
```

- A line is a row, and `|` stands between the values. Each is read as the type of its column reads text, and one with nothing in it is null.
- The tables can only be read. `insert` says so: `cannot insert into foreign table "city"`.
- To change the rows, change the option: `alter foreign table city options (set rows '...')`.

## What it shows

About PGOOD:

- **A table of functions that Postgres calls.** `FdwRoutine` has seven functions that no wrapper can do without. They are the service `pgapi.FdwRoutine_calls`, and `Table` is the layer for it: leave one out, and it does not compile. For writing, `ANALYZE` and the rest there are services of their own, and without a layer Postgres says that the table cannot do it.
- **A handler.** `given_handler` gives Postgres the table, filled by `pgapi.FdwRoutine_table.fill`. `returns: "fdw_handler"` is its type in SQL.
- **SQL of your own.** `@pg.sql` creates the wrapper and a server after the two functions that they name.
- **State between calls.** What a scan remembers is a struct of its own in the memory of the query, so there is nothing to free, also when the query fails.
- **Majors.** 17 and 18 each added an argument to `create_foreignscan_path`. `@pg.only` keeps the three versions of `path`, and the rest does not notice.
- **`pgsys.Raw`.** Reading and writing Postgres's structs by hand cannot be checked, so the functions that do it need `pgsys.Raw`, and you see which they are.

About [Blood](https://blood-lang.org):

- **`..s` in a struct**: `Scan { next: s.next + 1, ..s }` is `s` with another `next`.

## Before you start

You need `pgood` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
pgood init 18
```

## Run it

```sh
cd examples/given
pgood run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
pgood run -c "select * from pg_foreign_server"     # one statement, without psql
pgood run 17                                       # on another major, after `pgood init 17`
pgood stop                                         # stop the server
```

## Test it

```sh
pgood test
```

This runs the tests at the end of the source file, in a server that is made for the run and removed after it. The development server is not touched.

```sh
pgood test mistakes   # only tests with "mistakes" in their name
pgood test all        # on Postgres 15 to 19, after `pgood init all`
pgood test --release  # with the build that `pgood install` makes
```
