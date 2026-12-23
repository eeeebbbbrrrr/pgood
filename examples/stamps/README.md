# stamps

Trigger functions. `stamp` puts the time of the change into a column, `stay` keeps rows from being deleted, and `announce` says that the schema changed.

```text
create table place (name text, changed timestamptz);
create trigger stamp before insert or update on place for each row execute function stamp('changed');
insert into place values ('Oslo') returning name, changed = now() as stamped;
 name | stamped 
------+---------
 Oslo | t

create trigger stay before delete on place for each row execute function stay();
delete from place;
DELETE 0

create event trigger announce on ddl_command_end execute function announce();
create table other (n int);
NOTICE:  schema changed: ddl_command_end
```

An event trigger works for the whole database. `drop event trigger announce` ends it.

## What it shows

About PGOOD:

- **Trigger functions.** `@pg.trigger` and `@pg.event_trigger` make functions that `create trigger` and `create event trigger` accept. The triggers themselves are made in SQL, by whoever has the table.
- **What happens to the row** is a `pgood.TriggerResult`: `.Keep`, `.Skip` or `.Replace(row)`.
- **Postgres's own functions.** There is no trigger API of PGOOD's own yet. `stamp` reads the struct that Postgres fills and calls `heap_modify_tuple_by_cols`, through bindings that `pgood` makes from the headers.

About [Blood](https://blood-lang.org):

- **Services.** `needs { pgapi.Transaction, pgsys.Raw }` says what a function may reach. `stay` needs only `pgapi.Fields`, so it can read the event and do nothing else to the server.
- **Lifetimes.** `from { cx }` says that the new row lives in the memory context `cx`. The compiler refuses to let it live longer.
- **Raw memory is asked for.** `stamp` follows pointers, so `package.blood` has to say `ffi: Ffi {}`.

## Before you start

You need `pgood` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
pgood init 18
```

## Run it

```sh
cd examples/stamps
pgood run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
pgood run -c "\df"  # one statement, without psql
pgood run 17        # on another major, after `pgood init 17`
pgood stop          # stop the server
```

## Test it

```sh
pgood test
```

This runs the tests at the end of the source file: those marked `test` without a server, and those marked `@pg.test` in a server that is made for the run and removed after it. The development server is not touched.

```sh
pgood test event      # only tests with "event" in their name
pgood test all        # on Postgres 15 to 19, after `pgood init all`
pgood test --release  # with the build that `pgood install` makes
```
