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

create type car as (color text, doors int);
select row('red', 4)::car #= 'doors=>2' as car, bloodstore(row('red', 4)::car) as map;
   car   |             map              
---------+------------------------------
 (red,2) | "color"=>"red", "doors"=>"4"

create table paint (m bloodstore);
insert into paint select bloodstore('n', n::text) || 'color=>red' from generate_series(1, 1000) n;
create index on paint using gin (m);
select m from paint where m @> 'color=>red, n=>7';
            m             
--------------------------
 "n"=>"7", "color"=>"red"
```

## What it shows

About PGOOD:

- **A whole extension.** A type, operators, casts, sets, an aggregate, and classes for btree, hash, GIN and GiST, in a few files.
- **SQL of your own.** `@pg.sql` adds statements to the script, in the right place.
- **Index classes of your own.** `gin.blood` and `gist.blood` have the functions that GIN and GiST call. They take and give addresses, which are `internal` in SQL. What the indexes store and what follows from it are in `entries.blood` and `signature.blood`, which have no addresses. The GiST class has an option, `siglen`.
- **Rows of any type.** `bloodstore(record)` and `#=` in `record.blood` take a `pgsys.Datum` and ask Postgres for its columns.
- **A type that is read in place.** `Store` in `store.blood` is a struct of two views. A function that takes one reads the map where Postgres has it, and copies nothing. `NewStore` has the same fields and owns them: that is what the parser makes. In SQL both are `bloodstore`.
- **A result that is made in place.** `||` and `-` find out which pairs of their arguments stay, and write those where Postgres will read them, with the `StoreBuilder` that `pgood` makes for the type (`Runs` in `store.blood`).
- **Reading a part of a value.** Postgres stores a large map outside its row. `->`, `?` and `defined` take a `pgood.Stored<Store>`, and fetch the lengths, the keys and one value, not the rest (`lookup.blood`).

About [Blood](https://blood-lang.org):

- **Most of it needs no server.** The search and the merging in `store.blood` and the parser in `syntax.blood` are plain functions, and are tested without one.
- **Lifetimes.** `Store.value` returns a `view str` with `from { s }`: the value lives in the map `s`, and is not copied. The compiler refuses to use it any longer than that.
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

This runs the tests in `src/pure_tests.blood` and `src/in_server.blood`: those marked `test` without a server, and those marked `@pg.test` in a server that is made for the run and removed after it. The development server is not touched. The comparisons with `hstore` run only where Postgres has it.

```sh
pgood test parallel   # only tests with "parallel" in their name
pgood test all        # on Postgres 15 to 19, after `pgood init all`
pgood test --release  # with the build that `pgood install` makes
```

## Benchmarks

Against `hstore`, with the same maps in both. Medians of nine runs, or five for the indexes, on PostgreSQL 18.7 and an Apple M4 Pro that had other work to do, one process, release build.

| | `hstore` | `bloodstore` |
|---|---|---|
| `->` in 200 maps of 970 kB, stored uncompressed | 226 ms | 29 ms |
| `?` in the same maps | 209 ms | 20 ms |
| `->` in 1,000,000 maps of five pairs | 117 ms | 148 ms |
| `@>` in the same maps | 107 ms | 136 ms |
| `\|\|` with one pair | 199 ms | 358 ms |
| as text | 359 ms | 502 ms |
| `@>` with two pairs, through GIN, in 300,000 maps | 33 ms | 11 ms |
| `?` through GIN, in the same maps | 25 ms | 26 ms |
| build the GIN index | 3.1 s | 3.2 s |
| its size | 39 MB | 44 MB |
| `@>` with one rare pair, through GiST, in the same maps | 5 ms | 15 ms |
| build the GiST index | 6.8 s | 1.2 s |
| its size | 14 MB | 21 MB |

So it is faster where a map is large and one key is wanted, and slower where maps are small. In the GIN search, two keys share their values: `hstore` stores keys and values apart, finds twice as many maps as fit, and reads them all. `bloodstore` stores pairs. Postgres decompresses a value from its start, so the gain is smaller for a compressed one. To store a column uncompressed, use `alter table t alter m set storage external`.

To see the first row yourself, run `pgood run --release`, and then:

```sql
create extension hstore;
create table h (m hstore);
create table b (m bloodstore);
alter table h alter m set storage external;
alter table b alter m set storage external;
insert into h select hstore(array_agg('key' || n), array_agg(repeat(md5((n * i)::text), 30))) from generate_series(1, 200) i, generate_series(1, 1000) n group by i;
insert into b select m::text::bloodstore from h;
\timing on
select count(m -> 'key500') from h;
select count(m -> 'key500') from b;
```
