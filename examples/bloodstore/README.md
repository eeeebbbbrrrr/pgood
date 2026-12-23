# bloodstore

A map from text to text as a type, like `hstore`, with its functions and operators. A query moves over by changing the name of the type. This is the largest example, and it is still growing: [the plan](../../docs/plan/08-bloodstore.md).

```text
select 'color=>red, size=>10'::bloodstore || 'size=>12' as changed;
           changed            
------------------------------
 "size"=>"12", "color"=>"red"

select * from each('color=>red, size=>NULL');
  key  | value 
-------+-------
 size  | 
 color | red

select bloodstore_agg(k, v)::json from (values ('color', 'red'), ('size', '10')) t(k, v);
         bloodstore_agg         
--------------------------------
 {"size": "10", "color": "red"}
```

## What it shows

About PGOOD:

- **A whole extension.** A type, operators, casts, sets, an aggregate, and classes for btree and hash, in a few files.
- **SQL of your own.** `@pg.sql` adds statements to the script, in the right place.
- **Results that are not copied twice.** `->` returns a view of the value inside the map, and PGOOD copies it once, to Postgres.

About [Blood](https://blood-lang.org):

- **Most of it needs no server.** `store.blood` and `syntax.blood` know nothing of Postgres, and are tested without it.
- **Lifetimes.** `view str from { m }` says that the value lives in `m`. The compiler refuses to use it any longer than that.
- **Property tests.** Blood's `verify` package makes maps at random and looks for one that breaks a rule.

## Before you start

You need `pgood` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
pgood init 18
```

## Run it

```sh
cd examples/bloodstore
pgood run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
pgood run -c "select 'a=>1'::bloodstore -> 'a'"  # one statement, without psql
pgood run 17                                     # on another major, after `pgood init 17`
pgood stop                                       # stop the server
```

## Test it

```sh
pgood test
```

This runs the tests in `src/pure_tests.blood`, `src/in_server.blood` and beside the code: those marked `test` without a server, and those marked `@pg.test` in a server that is made for the run and removed after it. The development server is not touched. The comparison with `hstore` runs only where Postgres has it.

```sh
pgood test parallel   # only tests with "parallel" in their name
pgood test all        # on Postgres 15 to 19, after `pgood init all`
pgood test --release  # with the build that `pgood install` makes
```
