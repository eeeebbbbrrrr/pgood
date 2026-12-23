# words

Functions that return sets: the words of a text, the words with their places, and how often each occurs.

```text
select * from numbered_words('to be or not');
 place | word | before 
-------+------+--------
     1 | to   | 
     2 | be   | to
     3 | or   | be
     4 | not  | or

select * from count_words('{to be, or not to be}');
 word | times 
------+-------
 be   |     2
 not  |     1
 or   |     1
 to   |     2
```

## What it shows

About PGOOD:

- **Sets.** The last parameter, `row`, takes the rows: one call for each. Its type says what a row looks like. For a set that makes each row only when it is wanted, see [`numbers`](../numbers).
- **Three kinds of rows:** a plain value, columns named by `returns_table`, and a composite type.
- **Big sets.** Rows go to Postgres as they are made, which writes them to disk above `work_mem`.

About [Blood](https://blood-lang.org):

- **Functions as arguments.** `row` can be called and passed on, but not kept: it ends with the call. The test without a server gives it a block that collects rows in a list.
- **`fails E`** passes on whatever error `row` has, without naming it.
- **Views.** A word is a `view str` into the text, so splitting copies no words. The text itself is copied once, because `text: str` in a function that makes a set belongs to the function.

## Before you start

You need `pgood` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
pgood init 18
```

## Run it

```sh
cd examples/words
pgood run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
pgood run -c "select words('to be or not')"  # one statement, without psql
pgood run 17                                 # on another major, after `pgood init 17`
pgood stop                                   # stop the server
```

## Test it

```sh
pgood test
```

This runs the tests at the end of the source file: those marked `test` without a server, and those marked `@pg.test` in a server that is made for the run and removed after it. The development server is not touched.

```sh
pgood test sets       # only tests with "sets" in their name
pgood test all        # on Postgres 15 to 19, after `pgood init all`
pgood test --release  # with the build that `pgood install` makes
```
