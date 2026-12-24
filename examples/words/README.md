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

About Aorta:

- **Sets.** The last parameter, `row`, takes the rows: one call for each. Its type says what a row looks like. For a set that makes each row only when it is wanted, see [`numbers`](../numbers).
- **Three kinds of rows:** a plain value, columns named by `returns_table`, and a composite type.
- **Big sets.** Rows go to Postgres as they are made, which writes them to disk above `work_mem`.

About [Blood](https://blood-lang.org):

- **Functions as arguments.** `row` can be called and passed on, but not kept: it ends with the call. The test without a server gives it a block that collects rows in a list.
- **`fails E`** passes on whatever error `row` has, without naming it.
- **Views.** A word is a `view str` into the text, so splitting copies no words. The text itself is not copied either: `text: str` is lent.

## Before you start

You need `aorta` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
aorta init 18
```

## Run it

```sh
cd examples/words
aorta run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
aorta run -c "select words('to be or not')"  # one statement, without psql
aorta run 17                                 # on another major, after `aorta init 17`
aorta stop                                   # stop the server
```

## Test it

```sh
aorta test
```

This runs the tests at the end of the source file: those marked `test` without a server, and those marked `@pg.test` in a server that is made for the run and removed after it. The development server is not touched.

```sh
aorta test sets       # only tests with "sets" in their name
aorta test all        # on Postgres 15 to 19, after `aorta init all`
aorta test --release  # with the build that `aorta install` makes
```
