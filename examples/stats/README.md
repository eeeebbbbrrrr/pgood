# stats

Three aggregates: the geometric mean, the most common word, and a percentile.

```text
select geometric_mean(x), percentile(0.5) within group (order by x)
from (values (1.0), (2.0), (4.0)) v(x);
 geometric_mean | percentile 
----------------+------------
              2 |          2

select most_common(w) from unnest('{milk,tea,tea}'::text[]) w;
 most_common 
-------------
 tea
```

## What it shows

About PGOOD:

- **Aggregates.** `@pg.aggregate` goes on a struct, the state. `step` takes a row, and `finish` gives the result.
- **Parallel workers.** `combine` puts two states together. PGOOD carries the state from one process to the other, as bytes.
- **Moving windows.** `inverse` takes a row out again, so `geometric_mean` does not start over for each row of a window.
- **`WITHIN GROUP`.** What `finish` takes besides the state comes before it: `percentile(0.5)`.

About [Blood](https://blood-lang.org):

- **Methods make the aggregate.** They are ordinary functions, so the test without a server calls them directly.
- **`@derive`.** `bind.Pack` writes the code that turns a state with a `Map` into bytes and back.
- **Values and changes.** `mut s` is a state that a method changes. The other one, in `combine`, is only read.

## Before you start

You need `pgood` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
pgood init 18
```

## Run it

```sh
cd examples/stats
pgood run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
pgood run -c "select geometric_mean(x) from (values (2.0), (8.0)) v(x)"  # one statement, without psql
pgood run 17                                                             # on another major, after `pgood init 17`
pgood stop                                                               # stop the server
```

## Test it

```sh
pgood test
```

This runs the tests at the end of the source file: those marked `test` without a server, and those marked `@pg.test` in a server that is made for the run and removed after it. The development server is not touched.

```sh
pgood test parallel   # only tests with "parallel" in their name
pgood test all        # on Postgres 15 to 19, after `pgood init all`
pgood test --release  # with the build that `pgood install` makes
```
