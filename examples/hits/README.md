# hits

Counters that every session sees, and that write nothing to disk: for page views, calls of an API, or anything else that is counted often and may be lost when the server stops. A million in one query took 0.2 seconds on a laptop, in a release build.

```text
select hit('home'), hit('home'), hit('about us');
 hit | hit | hit 
-----+-----+-----
   1 |   2 |   1

select * from hits() order by hits desc;
   name   | hits 
----------+------
 home     |    2
 about us |    1
```

A rollback does not take a hit back. The counters are in shared memory, which Postgres sets aside when it starts, so the library has to be in `shared_preload_libraries`:

```text
shared_preload_libraries = 'hits'
hits.max = 5000
```

`hits.max` is how many counters there can be, 1000 if you do not say.

## What it shows

About Aorta:

- **Two hooks for shared memory.** `Ask` says how much is needed, `Make` creates the table in it. Each calls `h.prev()`, so other extensions get their turn.
- **A struct in shared memory.** `Counter` is `@repr(C)`, so it lies there as C would lay it out, and Postgres's own hash table finds it by its name.
- **Locks that cannot be left locked.** `LWLockAcquire` gives a `held` that has to go to `LWLockRelease`, and that knows its lock. Without that the code does not compile. `defer` does it, also after an error.
- **Atomics.** A counter that exists needs only the shared lock, so sessions count at the same time.
- **`aorta.Session<Place>`.** What a function found is kept for its next call in the session.
- **A setting in two lines.** `hits.max` is an operation of a service with `@pg.settings`, and `Settings.max()` reads it as an `i32`. `postmaster` says that Postgres takes it only when it starts. So `aorta run` and `aorta test` load the library then, and a session that loads it later gets an error that says what to do.
- **One source for all versions.** `@pg.only` is for a function that has other parameters in 19.
- **Where it is still low level.** The hash table is used through `pgsys`, so the compiler does not check that the lock is held when it is read.

About [Blood](https://blood-lang.org):

- **`if known(p, key)? is .Some(n) { n } else { .. }`** tests an `Option` and names what is in it.

## Before you start

You need `aorta` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
aorta init 18
```

## Run it

```sh
cd examples/hits
aorta run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
aorta run -c "select * from hits()"  # one statement, without psql
aorta run 17                         # on another major, after `aorta init 17`
aorta stop                           # stop the server
```

## Test it

```sh
aorta test
```

This runs the tests at the end of the source file, in a server that is made for the run and removed after it. The development server is not touched.

```sh
aorta test limit      # only tests with "limit" in their name
aorta test all        # on Postgres 15 to 19, after `aorta init all`
aorta test --release  # with the build that `aorta install` makes
```
