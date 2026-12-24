# numbers

Two sets that make a row only when Postgres asks for one: the Fibonacci numbers, and the way of a number to 1 (halve it if it is even, else take three times it and one more).

```text
select fibonacci() limit 8;
 fibonacci 
-----------
         0
         1
         1
         2
         3
         5
         8
        13

select step, number from way_to_one(6) where step < 4;
 step | number 
------+--------
    0 |      6
    1 |      3
    2 |     10
    3 |      5
```

## What it shows

About Aorta:

- **Sets on demand.** `@pg.series` goes on a struct with `start` and `next`. In the list of a `SELECT`, `LIMIT 8` makes eight rows and no more. In `FROM`, Postgres collects the whole set first, as it does for any function. For the simpler form, which makes all rows at once, see [`words`](../words).
- **State between rows** is the struct. Aorta keeps it from call to call, and drops it after the last row or when the query stops early.
- **Default arguments.** `@pg.arg(default: "''")` gives `prefix` one in SQL.

About [Blood](https://blood-lang.org):

- **`mut`.** `next` changes the struct, and its signature says so.
- **`?` on an `Option`** leaves the function with `.None`, which ends the set.
- **Overflow is not silent.** `checked_add` fails when the sum no longer fits, and `catch` turns that into `.None`: there is no number after the last one that fits.

## Before you start

You need `aorta` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
aorta init 18
```

## Run it

```sh
cd examples/numbers
aorta run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
aorta run -c "select fibonacci() limit 8"  # one statement, without psql
aorta run 17                               # on another major, after `aorta init 17`
aorta stop                                 # stop the server
```

## Test it

```sh
aorta test
```

This runs the tests at the end of the source file: those marked `test` without a server, and those marked `@pg.test` in a server that is made for the run and removed after it. The development server is not touched.

```sh
aorta test columns    # only tests with "columns" in their name
aorta test all        # on Postgres 15 to 19, after `aorta init all`
aorta test --release  # with the build that `aorta install` makes
```
