# skim

Looks into large files that are kept in a `bytea`, such as logs and exports: how many lines they have, some of the lines, and those with a word. It reads a piece at a time, so it needs no more memory for a file of a gigabyte than for a small one.

```text
create table log (name text, file bytea);
alter table log alter file set storage external;
insert into log select 'today', string_agg(format(E'%s GET /item/%s %s\n', n, n % 97, case n % 250000 when 77 then 500 else 200 end), '' order by n)::bytea
  from generate_series(1, 1000000) n;

select name, pg_size_pretty(length(file)::bigint) as size, line_count(file) from log;
 name  | size  | line_count 
-------+-------+------------
 today | 23 MB |    1000000

select l.* from log, lines(file, 500000, 2) l;
  line  |          text           
--------+-------------------------
 500000 | 500000 GET /item/62 200
 500001 | 500001 GET /item/63 200

select l.* from log, lines_with(file, ' 500') l;
  line  |          text           
--------+-------------------------
     77 | 77 GET /item/77 500
 250077 | 250077 GET /item/11 500
 500077 | 500077 GET /item/42 500
 750077 | 750077 GET /item/73 500
```

`storage external` keeps the file without compression. Of a compressed one Postgres cannot give a piece without what is before it, so that is fetched as a whole, once.

## What it shows

About Aorta:

- **A memory context of your own.** What a function makes in `cx` stays until Postgres is done with the call. `each_piece` makes a child of it with `cx.child()?` for one piece of the file, empties that with `reset` before the next, and `delete`s it at the end.
- **A part of a value.** The parameter is an `aorta.Bytea`, which is not fetched until somebody asks. `file.slice(cx, at, len)?` fetches only that part. A `[u8]` would be the whole file.
- **How much memory it is.** `cx.used()` counts what a context and those below it hold. The test `little_memory` uses it.

About [Blood](https://blood-lang.org):

- **`defer`** deletes the context however the function ends, after an error too.
- **Lifetimes.** A piece is a view of the memory of its context. To use it after `reset` does not compile.
- **Functions that take a block.** `each_line(cx, file) { i, line => .. }` reads like a loop. The block says with `true` or `false` whether to go on.

## Before you start

You need `aorta` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
aorta init 18
```

## Run it

```sh
cd examples/skim
aorta run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
aorta run -c "select line_count('one line')"  # one statement, without psql
aorta run 17                                  # on another major, after `aorta init 17`
aorta stop                                    # stop the server
```

## Test it

```sh
aorta test
```

This runs the tests at the end of the source file: those marked `@pg.test`, in a server that is made for the run and removed after it. The development server is not touched.

```sh
aorta test large      # only tests with "large" in their name
aorta test all        # on Postgres 15 to 19, after `aorta init all`
aorta test --release  # with the build that `aorta install` makes
```
