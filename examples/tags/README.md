# tags

Keeps lists of tags in a `text[]` tidy, so that two lists with the same tags are equal, and compares them.

```text
select tidy('{Red," light blue ",red,NULL}'), tags('cotton, Red'), alike('{red,cotton}', '{red,wool}');
        tidy        |     tags     |       alike        
--------------------+--------------+--------------------
 {"light blue",red} | {cotton,red} | 0.3333333333333333
```

`tags` makes a list of a text, `retag` renames a tag, and `shared` gives the tags that two lists have in common. They are immutable, so a table can keep its tags tidy by itself:

```sql
create table shirt (written text, tags text[] generated always as (tags(written)) stored);
create index on shirt using gin (tags);
```

## What it shows

About Aorta:

- **Arrays, in two ways.** `tidy` takes a `[Option<str>]`: a list of texts that is made for the call. That is the simplest. `shared` and `alike` take an `aorta.Array<aorta.Text>`: a handle, whose texts are read where Postgres has them.
- **NULL in an array** is `.None`. A parameter `[str]` would refuse it with an error.
- **A `Vec<str>` as a result** is a `text[]`.

About [Blood](https://blood-lang.org):

- **Views in a list.** `words` returns a `Vec<view str>` with `from { a }`: a list of its own, of texts that belong to the array. The compiler refuses to use them any longer than that.
- **Comprehensions.** `[t.clone() for t in tags if t is .Some(t)]` takes the tags that are not NULL out of their `Option`.

## Before you start

You need `aorta` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
aorta init 18
```

## Run it

```sh
cd examples/tags
aorta run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
aorta run -c "select tags('cotton, Red')"  # one statement, without psql
aorta run 17                               # on another major, after `aorta init 17`
aorta stop                                 # stop the server
```

## Test it

```sh
aorta test
```

This runs the tests at the end of the source file: those marked `test` without a server, and those marked `@pg.test` in a server that is made for the run and removed after it. The development server is not touched.

```sh
aorta test column     # only tests with "column" in their name
aorta test all        # on Postgres 15 to 19, after `aorta init all`
aorta test --release  # with the build that `aorta install` makes
```
