# announce

Tells listeners what a transaction changed, with one notification for each table. `NOTIFY` in a trigger would send one for each row.

```text
create table visit (page text);
create trigger announce after insert or update or delete on visit
    for each row execute function announce('changes');

listen changes;

begin;
insert into visit select 'home' from generate_series(1, 1000);
delete from visit where ctid = '(0,1)';
commit;
Asynchronous notification "changes" with payload "{"table":"visit","inserted":1000,"updated":0,"deleted":1}" received from server process with PID 22715.
```

Nothing is sent if the transaction rolls back, and what was rolled back to a savepoint is not counted. `unsent()` shows what a commit would send now. `TRUNCATE` is not counted, since it has no rows for a trigger.

## What it shows

About Aorta:

- **Callbacks at the end of a transaction.** `RegisterXactCallback` has a service for each event, and a layer is written only for those that matter. `Send` runs before the commit, where Postgres still takes an error and a notification. `Forget` runs during an abort. If it could fail, it would not compile.
- **Subtransactions.** Each has its own counts. When it ends well they go to its parent, and when it is rolled back they are dropped.
- **State between calls.** The counts are in the memory of the transaction, so nothing has to free them. Postgres keeps the address of the first under a name, with `find_rendezvous_variable`.
- **A test with three sessions.** `@pg.test(isolated)` is not rolled back. One session listens, another commits, and the test sees what arrives.

About [Blood](https://blood-lang.org):

- **`{ inserted: n, ..c }`** is a copy of `c` with one field changed.
- **`@derive(std.Json)`** makes a struct into JSON: `std.json.encode(Message { .. })`.

## Before you start

You need `aorta` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
aorta init 18
```

## Run it

```sh
cd examples/announce
aorta run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
aorta run -c "select * from unsent()"  # one statement, without psql
aorta run 17                           # on another major, after `aorta init 17`
aorta stop                             # stop the server
```

## Test it

```sh
aorta test
```

This runs the tests at the end of the source file, in a server that is made for the run and removed after it. The development server is not touched.

```sh
aorta test subtransactions  # only tests with "subtransactions" in their name
aorta test all              # on Postgres 15 to 19, after `aorta init all`
aorta test --release        # with the build that `aorta install` makes
```
