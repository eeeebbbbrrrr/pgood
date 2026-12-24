# slow

Says which queries were slow, to whoever sent them. It also sees the queries inside functions, which the time of the whole statement hides.

```text
set slow.after = '100ms';
create function report() returns text language plpgsql as $$
begin
  perform count(*) from generate_series(1, 10) n;
  perform pg_sleep(0.3);
  return 'done';
end $$;

select report();
NOTICE:  302 ms: SELECT pg_sleep(0.3)
NOTICE:  302 ms: select report()
 report 
--------
 done
```

`slow.after` is one second if you do not set it, and -1 turns the notices off. The time is that of running the query. Planning it is not included, and commands such as `CREATE INDEX` are not watched.

Every session has to load the library: put `slow` into `session_preload_libraries`, as `pgood.toml` does for the server of `pgood run`.

## What it shows

About PGOOD:

- **A hook around something.** What stands before `h.next()?` happens before the query runs, what stands after it happens afterwards. If the query fails, the rest is skipped.
- **Take what you need first.** `next` uses `h` up, so `Watch` takes the query out of it before. Reading `h.queryDesc` afterwards does not compile.
- **Notices.** `pgood.notice` sends a message to the client. It is not an error, and the query goes on.
- **A setting with a unit.** `after` returns an `Option<std.time.Duration>`: users write `'100ms'` or `'2s'`, and nobody has to remember in what it is kept. With `off: -1` the number that means "never" is `.None`, so no code can compute with it.
- **A test that sees notices.** `pgood.testing.session()` opens a session of its own, and `notices()` gives what it was told. [More about tests](../../docs/testing.md).

About [Blood](https://blood-lang.org):

- **`all[start..end]`** is a part of a text, counted in bytes. It copies nothing until `clone`.

## Before you start

You need `pgood` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
pgood init 18
```

## Run it

```sh
cd examples/slow
pgood run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
pgood run -c "select pg_sleep(1.5)"  # one statement, without psql
pgood run 17                         # on another major, after `pgood init 17`
pgood stop                           # stop the server
```

## Test it

```sh
pgood test
```

This runs the tests at the end of the source file: those marked `test` without a server, and those marked `@pg.test` in a server that is made for the run and removed after it. The development server is not touched.

```sh
pgood test several    # only tests with "several" in their name
pgood test all        # on Postgres 15 to 19, after `pgood init all`
pgood test --release  # with the build that `pgood install` makes
```
