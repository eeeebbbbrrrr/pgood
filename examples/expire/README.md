# expire

Deletes rows when they are old. The table `expiry` says which, and a background worker looks at it once a minute. No cron job, and nothing to call.

```text
create table visit (page text, at timestamptz);
insert into visit values ('home', now()), ('about', now() - interval '3 days'), ('home', now() - interval '40 days');
insert into expiry values ('visit', 'at', '30 days');
```

A little later:

```text
select * from visit;
 page  |              at               
-------+-------------------------------
 home  | 2026-12-23 13:25:00.563355-05
 about | 2026-12-20 13:25:00.563355-05

update expiry set keep = '1 day';
select * from expire_now();
 name  | deleted 
-------+---------
 visit |       1
```

A worker is started with the server, so the library has to be in `shared_preload_libraries`. Each worker has one database:

```text
shared_preload_libraries = 'expire'
expire.database = 'shop'
expire.every = '10min'
```

`aorta.toml` has such settings for the server of `aorta run`, where the worker looks every five seconds. If the database is made after the start of the server, the worker finds it ten seconds later at most.

## What it shows

About Aorta:

- **A background worker.** `start` registers it when the server loads the library, and Postgres runs `work` in a process of its own. `@pg.export` puts it into the library under the name that Postgres looks for, and checks that it takes what a worker is given.
- **Transactions of your own.** A worker has none until it starts one. `begin` and `end` are around the work, and every rule gets its own. The worker has `pgapi.Transaction` only between the two, by `provide`, so nothing that needs a transaction compiles outside of it. `StartTransactionCommand` gives a `begun`, which has to go to the commit or to the abort: forgetting both does not compile. The two need `pgsys.Raw`, because the end of a transaction also ends what is still open in it, and no type says what that is.
- **What an error does.** One in a rule is written to the log, and the next rule has its turn. Any other ends the worker, and Postgres starts it again.
- **Queries.** `rules` reads its table with `cx.rows`, and `delete` runs a statement with `cx.run`, which gives the number of rows. The name of the table cannot be an argument, so Postgres quotes it, with `regclass` and `format`.
- **Settings.** `expire.every` returns a `std.time.Duration`: users write `'10min'`, and `Settings.every()` is a length of time, not a number of something. `sighup` lets it change while the server runs: a reload wakes the worker. `expire.database` is a `postmaster` setting, which Postgres takes only when it starts. So `aorta run` and `aorta test` load the library then, and a session that loads it later gets an error that says what to do.
- **Rights.** The worker is a superuser, but a trigger is the code of the table's owner. So each delete runs as that owner, as `VACUUM` and `REINDEX` do it.
- **A table that belongs to the extension.** `@pg.sql` creates `expiry`, and `pg_dump` keeps its rows.
- **Where it is still low level.** Postgres's functions for latches and signals are called as they are, through `pgsys`. The compiler cannot check those calls.
- **A test of the worker.** `@pg.test(isolated, conf: ..)` runs in a server of its own with other settings, and `until` waits for the worker to delete.

About [Blood](https://blood-lang.org):

- **`errdefer`** says what is to be done if the block ends with an error, and only then. In `begin` it undoes the transaction that was just started.

## Before you start

You need `aorta` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
aorta init 18
```

## Run it

```sh
cd examples/expire
aorta run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
aorta run -c "select * from expire_now()"  # one statement, without psql
aorta run 17                               # on another major, after `aorta init 17`
aorta stop                                 # stop the server
```

## Test it

```sh
aorta test
```

This runs the tests at the end of the source file, in a server that is made for the run and removed after it. The development server is not touched.

```sh
aorta test triggers   # only tests with "triggers" in their name
aorta test all        # on Postgres 15 to 19, after `aorta init all`
aorta test --release  # with the build that `aorta install` makes
```
