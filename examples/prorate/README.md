# prorate

Shares an amount among the months of a period, by days: for a subscription that starts in the middle of a month, or a rent. The shares are rounded, and still add up to the amount.

```text
select * from prorate(100, '[2026-01-17, 2026-03-10)');
   start    | days | share 
------------+------+-------
 2026-01-17 |   15 | 28.85
 2026-02-01 |   28 | 53.84
 2026-03-01 |    9 | 17.31

create table subscription (customer text, price numeric, during daterange);
insert into subscription values
  ('Ada', 100, '[2026-01-17, 2026-03-10)'), ('Bob', 59.90, '[2026-02-01, 2026-04-30]');

select to_char(start, 'YYYY-MM') as month, sum(share)
from subscription, prorate(price, during) group by 1 order by 1;
  month  |  sum  
---------+-------
 2026-01 | 28.85
 2026-02 | 72.68
 2026-03 | 38.18
 2026-04 | 20.19

select * from prorate(100, '[2026-01-17,)');
ERROR:  the period needs a first and a last day
```

`prorate(100, during, 0)` rounds to whole numbers. Without the third argument it is two decimals.

## What it shows

About Aorta:

- **`numeric`.** `aorta.Numeric` is the value where Postgres has it, and Postgres's own functions compute with it, so the results are those of SQL. A new one is made in `cx`, the memory of the call.
- **Ranges.** `during.read()` gives the bounds, or `.Empty`. `match` makes you think of a range without an end. Postgres writes every `daterange` with its first day and the day after its last, so `[a, b]` needs no case of its own.
- **Dates.** `aorta.Date` counts days, so two of them can be compared and subtracted. `to_std` gives year, month and day, or `.None` for `infinity`.
- **A default in SQL.** `@pg.arg(default: "2")` lets the caller leave out the last argument.

About [Blood](https://blood-lang.org):

- **`match` that must cover everything.** The last case, `_`, is what is left: a range that is open on one side.
- **Small functions beside the tests.** `next_month` knows nothing of Postgres, and its test runs without a server.

## Before you start

You need `aorta` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
aorta init 18
```

## Run it

```sh
cd examples/prorate
aorta run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
aorta run -c "select * from prorate(100, '[2026-01-17, 2026-03-10)')"  # one statement, without psql
aorta run 17                                                           # on another major, after `aorta init 17`
aorta stop                                                             # stop the server
```

## Test it

```sh
aorta test
```

This runs the tests at the end of the source file: those marked `test` without a server, and those marked `@pg.test` in a server that is made for the run and removed after it. The development server is not touched.

```sh
aorta test rounding   # only tests with "rounding" in their name
aorta test all        # on Postgres 15 to 19, after `aorta init all`
aorta test --release  # with the build that `aorta install` makes
```
