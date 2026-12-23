# squeeze

Compresses `bytea` with the compression that Postgres has built in. Postgres compresses a long value in a table by itself. This helps where it does not: for what is sent elsewhere, and for many short values that are long only together.

```text
create table line as
  select n, format('GET /shop/item/%s 200 %s ms', n % 97, n % 13) as text from generate_series(1, 100000) n;

select sum(length(text)) as before from line;
 before  
---------
 2612767

select sum(length(z)) as together
from (select squeeze(string_agg(text, E'\n' order by n)::bytea) z from line group by n / 1000) x;
 together 
----------
   458070

select convert_from(unsqueeze(squeeze(repeat('to be or not to be, ', 3)::bytea)), 'UTF8');
                         convert_from                         
--------------------------------------------------------------
 to be or not to be, to be or not to be, to be or not to be, 

select unsqueeze('nonsense');
ERROR:  this does not come from squeeze, or it is damaged
```

A value that does not get shorter is kept as it is, and is five bytes longer.

## What it shows

About PGOOD:

- **`bytea` without a copy.** The parameter `b: [u8]` is where Postgres has the bytes, and Postgres's compression reads them there. Only the result is copied, once.
- **Functions of Postgres that take a pointer and a length.** They are in `pgsys` as C has them. `at` makes the pointer.
- **Data that may be damaged.** `unsqueeze` gets bytes from anywhere, so it checks the length before it makes room for it, and says what is wrong with an SQLSTATE.

About [Blood](https://blood-lang.org):

- **`Option` with a pair.** `read_head` gives both things that it found, or `.None`. `let .Some((packed, len)) = .. else { .. }` takes them apart.
- **Comprehensions.** `[0u8 for _ in 0..n]` is a list of `n` zeros.

## Before you start

You need `pgood` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
pgood init 18
```

## Run it

```sh
cd examples/squeeze
pgood run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
pgood run -c "select squeeze('short')"  # one statement, without psql
pgood run 17                            # on another major, after `pgood init 17`
pgood stop                              # stop the server
```

## Test it

```sh
pgood test
```

This runs the tests at the end of the source file: those marked `test` without a server, and those marked `@pg.test` in a server that is made for the run and removed after it. The development server is not touched.

```sh
pgood test lost       # only tests with "lost" in their name
pgood test all        # on Postgres 15 to 19, after `pgood init all`
pgood test --release  # with the build that `pgood install` makes
```
