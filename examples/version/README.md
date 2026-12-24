# version

Versions of software as a type. As text, `1.10.2` comes before `1.9.0`. As a `version` it comes after. A second type, `release`, has a name and a list of changes.

```text
select v from unnest('{1.10.2,1.9,2.0}'::version[]) v order by v;
   v    
--------
 1.9.0
 1.10.2
 2.0.0

select '1.10.2'::version ~> '1.9' as fits, 'spring: faster, smaller'::release + 'nicer' as release;
 fits |            release             
------+--------------------------------
 t    | spring: faster, smaller, nicer
```

## What it shows

About Aorta:

- **Types of your own.** `@pg.type` with `parse` and `print` is a type that can be stored in tables. `Version` has a fixed size and is read where it is stored. `Release` can be of any length: it is stored as packed bytes, and unpacked for each use.
- **Indexes.** `@pg.ordered` and `@pg.hashed` make the comparison operators and the classes for btree and hash, so `ORDER BY`, `GROUP BY` and joins work. `Version` has both. `Release` has neither, so it cannot be sorted.
- **Operators and casts:** `@pg.operator(name: "~>")` on a function, and `@pg.cast` on the type.
- **The binary protocol,** for `Version`, with `send` and `recv`.

About [Blood](https://blood-lang.org):

- **Traits.** `impl aorta.InOut for Version` says how a version is read and printed.
- **`@derive(Ord)`** compares the fields from first to last. That is the order of versions, and the one that SQL uses.
- **Errors as values.** `catch` turns a number that cannot be read into the message that Postgres users know.

## Before you start

You need `aorta` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
aorta init 18
```

## Run it

```sh
cd examples/version
aorta run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
aorta run -c "select '1.10'::version > '1.9'"  # one statement, without psql
aorta run 17                                   # on another major, after `aorta init 17`
aorta stop                                     # stop the server
```

## Test it

```sh
aorta test
```

This runs the tests at the end of the source file: those marked `test` without a server, and those marked `@pg.test` in a server that is made for the run and removed after it. The development server is not touched.

```sh
aorta test indexes    # only tests with "indexes" in their name
aorta test all        # on Postgres 15 to 19, after `aorta init all`
aorta test --release  # with the build that `aorta install` makes
```
