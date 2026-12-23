# survey

Looks at every table of a schema: how many rows it has, counted and not estimated, and in which columns a value is.

```text
create table city (id int, name text);
insert into city values (1, 'Oslo'), (2, 'Bergen');
create table trip ("From" text, day date);
insert into trip values ('Oslo', '2026-05-17'), ('Oslo', null);

select * from row_counts('public');
 name | rows 
------+------
 city |    2
 trip |    2

select * from where_is('public', 'Oslo');
 name |  col   | rows 
------+--------+------
 city | name   |    1
 trip | "From" |    2
```

## What it shows

About PGOOD:

- **Queries from an extension.** Postgres has an interface for this, called SPI. PGOOD has none of its own yet, so `ask` calls `SPI_execute_with_args` through the bindings that `pgood` makes from the headers. Copy `ask` if you need the same.
- **What is opened gets closed.** `SPI_connect` gives a `spi`, and without `SPI_finish(move spi)` the function does not compile. With `defer` it is said once, for errors too.
- **Values are arguments, not text in the query.** `ask` hands them over as `$1` and `$2`, so a quote in one is harmless. Names of tables cannot be arguments: `regclass` and `quote_ident` write them so that they can stand in a query.
- **Rows are given away one at a time**, to `row`, the last parameter.

About [Blood](https://blood-lang.org):

- **Linear types.** `spi` must be used up exactly once. No other language feature is needed to never forget it.
- **Comprehensions.** `[.. for t in ..]` makes a list, and one inside another makes rows of columns.

## Before you start

You need `pgood` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
pgood init 18
```

## Run it

```sh
cd examples/survey
pgood run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
pgood run -c "select * from row_counts('pg_catalog')"  # one statement, without psql
pgood run 17                                           # on another major, after `pgood init 17`
pgood stop                                             # stop the server
```

## Test it

```sh
pgood test
```

This runs the tests at the end of the source file, in a server that is made for the run and removed after it. The development server is not touched.

```sh
pgood test value      # only tests with "value" in their name
pgood test all        # on Postgres 15 to 19, after `pgood init all`
pgood test --release  # with the build that `pgood install` makes
```
