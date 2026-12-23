# changes

Gives out every change of every table as a line of JSON, for a program that keeps a search index, a cache or another database up to date. It is an output plugin for logical decoding: Postgres reads its write-ahead log, and calls the plugin for each change of a transaction that was committed.

```text
create table visit (id int primary key, page text, at date);
select 'ready' from pg_create_logical_replication_slot('mine', 'changes');

insert into visit values (1, 'home', '2026-05-17');
update visit set page = 'about "us"' where id = 1;
begin; insert into visit values (2, 'lost'); rollback;
delete from visit;

select data from pg_logical_slot_get_changes('mine', null, null);
                                       data                                       
----------------------------------------------------------------------------------
 {"insert":"public.visit","new":{"id":1,"page":"home","at":"2026-05-17"}}
 {"update":"public.visit","new":{"id":1,"page":"about \"us\"","at":"2026-05-17"}}
 {"delete":"public.visit","old":{"id":1,"page":null,"at":null}}
```

A program that wants the changes as they happen runs `pg_recvlogical --slot mine --start -f -`. Postgres keeps its log until they are read, so drop a slot that nobody reads: `select pg_drop_replication_slot('mine')`.

- For a delete, Postgres logs only the primary key, and the other columns are null. `alter table visit replica identity full` makes it log everything.
- An update does not log a long value that it did not change. That is null too.

Two settings are needed. The second names the libraries that may be used as a plugin:

```text
wal_level = 'logical'
output_plugin_libraries = 'changes'
```

## What it shows

About PGOOD:

- **A table of functions.** An output plugin is a C struct of callbacks. Each group of them is a service in `pgapi`, `Each` is the layer for the one that gets the changes, and `fill` puts them all into the struct.
- **A function that Postgres finds by its name.** `_PG_output_plugin_init` is not in SQL. `@pg.export` puts `plugin` into the library under that name.
- **Memory for a moment.** `cx.scratch()` makes a memory context for one change and frees it, so a transaction with a million changes needs no more than its largest row.
- **Calling a function of SQL.** `row_to_json` does the work, called by its number.
- **Majors.** Up to 16, Postgres gives a row in a buffer of its own. `@pg.only` keeps both versions of `tuple`, and the rest does not notice.
- **A test that commits.** A plugin is given only what was committed, so the test is `isolated`: it has a server of its own. [More about tests](../../docs/testing.md).

About [Blood](https://blood-lang.org):

- **`match` with constants**, and `_` for the rest.

## Before you start

You need `pgood` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
pgood init 18
```

## Run it

```sh
cd examples/changes
pgood run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
pgood run -c "select * from pg_replication_slots"  # one statement, without psql
pgood run 17                                       # on another major, after `pgood init 17`
pgood stop                                         # stop the server
```

## Test it

```sh
pgood test
```

This runs the tests at the end of the source file, in a server that is made for the run and removed after it. The development server is not touched.

```sh
pgood test committed  # only tests with "committed" in their name
pgood test all        # on Postgres 15 to 19, after `pgood init all`
pgood test --release  # with the build that `pgood install` makes
```
