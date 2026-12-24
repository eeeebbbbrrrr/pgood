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

- **Queries from an extension.** `cx.rows` gives every row of a query, and `cx.value` its one value. Postgres runs them through its interface for that, called SPI, which PGOOD opens and closes.
- **Values are arguments, not text in the query.** The tuple behind the query has them, as `$1` and `$2`, so a quote in one is harmless. Names of tables cannot be arguments: `regclass` and `quote_ident` write them so that they can stand in a query.
- **Columns have types.** `t.get<pgood.Text>(1)?` is an `Option`, because any column can be NULL. A column of another type is an error that names both.
- **Rows are given away one at a time**, to `row`, the last parameter.

About [Blood](https://blood-lang.org):

- **Views.** A row and its texts are read where Postgres put them, without a copy. The compiler knows that they last as long as `cx`, and refuses to keep one longer.
- **`let .Some(name) = .. else { continue }`** takes the value out of an `Option`, or goes on with the next row.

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
