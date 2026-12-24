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

create table shirt (m bloodstore);
insert into shirt values ('color=>red');
update shirt set m['size'] = '10';
select m, m['color'] from shirt;
              m               |  m  
------------------------------+-----
 "size"=>"10", "color"=>"red" | red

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

About Aorta:

- **A whole extension.** A type, operators, casts, sets, an aggregate, and classes for btree, hash, GIN and GiST, in a few files.
- **SQL of your own.** `@pg.sql` adds statements to the script, in the right place.
- **Index classes of your own.** `gin.blood` and `gist.blood` have the functions that GIN and GiST call. They take and give addresses, which are `internal` in SQL. What the indexes store and what follows from it are in `entries.blood` and `signature.blood`, which have no addresses. The GiST class has an option, `siglen`.
- **Subscripts.** `@pg.type(subscript: ..)` names the function that tells Postgres about `m['key']`. `subscripts.blood` has the layers for what Postgres then calls: once for a statement, and for each row.
- **Rows of any type.** `bloodstore(record)` and `#=` in `record.blood` take a `pgsys.Datum` and ask Postgres for its columns.
- **A type that is read in place.** `Store` in `store.blood` is a struct of two views. A function that takes one reads the map where Postgres has it, and copies nothing. `NewStore` has the same fields and owns them: that is what the parser makes. In SQL both are `bloodstore`.
- **A result that is made in place.** `||` and `-` find out which pairs of their arguments stay, and write those where Postgres will read them, with the `StoreBuilder` that `aorta` makes for the type (`Runs` in `store.blood`).
- **Reading a part of a value.** Postgres stores a large map outside its row. `->`, `m['key']`, `?` and `defined` take an `aorta.Stored<Store>`, and fetch the lengths, the keys and one value, not the rest (`lookup.blood`).

About [Blood](https://blood-lang.org):

- **Most of it needs no server.** The search and the merging in `store.blood` and the parser in `syntax.blood` are plain functions, and are tested without one.
- **Lifetimes.** `Store.value` returns a `view str` with `from { s }`: the value lives in the map `s`, and is not copied. The compiler refuses to use it any longer than that.
- **Property tests.** Blood's `verify` package makes maps at random and looks for one that breaks a rule.

## Before you start

You need `aorta` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
aorta init 18
```

## Run it

```sh
cd examples/bloodstore
aorta run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
aorta run -c "select 'a=>1'::bloodstore -> 'a'"  # one statement, without psql
aorta run 17                                     # on another major, after `aorta init 17`
aorta stop                                       # stop the server
```

## Test it

```sh
aorta test
```

This runs the tests in `src/pure_tests.blood` and `src/in_server.blood`: those marked `test` without a server, and those marked `@pg.test` in a server that is made for the run and removed after it. The development server is not touched. The comparisons with `hstore` run only where Postgres has it.

```sh
aorta test parallel   # only tests with "parallel" in their name
aorta test all        # on Postgres 15 to 19, after `aorta init all`
aorta test --release  # with the build that `aorta install` makes
```

## Benchmarks

Against `hstore`, with the same maps in both. Medians of nine runs, or of five to build an index. One machine for all, and one run for both sides of each part: an AMD Threadripper 3970X with other work to do, Debian, PostgreSQL 18, one process, release build.

| | `hstore` | `bloodstore` |
|---|---|---|
| **200 maps of 1,000 pairs, 970 kB each, outside their rows** | | |
| `->`, stored uncompressed | 45 ms | 5.0 ms |
| `?` | 46 ms | 3.7 ms |
| `->`, compressed with `lz4` | 20 ms | 16 ms |
| **1,000,000 maps of five pairs** | | |
| `->` | 114 ms | 136 ms |
| `?` | 104 ms | 98 ms |
| `@>` | 117 ms | 122 ms |
| `=` | 110 ms | 61 ms |
| `\|\|` with one pair | 176 ms | 321 ms |
| `-` of one key | 133 ms | 242 ms |
| as text | 288 ms | 399 ms |
| **300,000 maps of four or five pairs, GIN** | | |
| `@>` with two pairs, 33,334 found | 34 ms | 12 ms |
| `@>` with one rare pair, 10 found | 0.19 ms | 0.07 ms |
| `?`, 30,000 found | 5.9 ms | 6.1 ms |
| build the index | 2.2 s | 1.9 s |
| its size | 21 MB | 27 MB |
| **the same maps, GiST** | | |
| `@>` with two pairs | 39 ms | 66 ms |
| `@>` with one rare pair | 72 ms | 15 ms |
| `?` | 19 ms | 32 ms |
| build the index | 11.7 s | 1.2 s |
| its size | 15 MB | 21 MB |

- **Large maps.** `bloodstore` fetches the lengths, the keys and one value, and `hstore` all of the map. With `lz4` Postgres decompresses everything for any part, so little is gained.
- **Small maps.** Reading 1,000,000 rows without looking into them takes 48 ms of each number. The search is as fast as `hstore`'s. `->` also has to make a text: the first memory that is taken for a row costs Postgres about 20 ns, and `hstore`, which copies every map before it reads it, has paid that already.
- **Results.** `||`, `-` and the text of a small map take longer, because their code is general: it copies runs of pairs from any number of maps, and checks every place that it writes to. For `||` with one pair these are about 3,600 instructions, and `hstore` needs 1,700. About 600 of them are Aorta's, for the call and for writing the result in six pieces. With 60 pairs both take the same time, within a tenth.
- **GIN.** In the search for two pairs, two keys share their values. `hstore` stores keys and values apart, finds twice as many maps as fit, and reads them all. `bloodstore` stores pairs.
- **GiST.** `bloodstore` finds fewer maps in vain, and takes longer to look at an entry of the index. For the rare pair, `hstore`'s index excluded no map at all. With another word it can be better.

Subscripts were measured on another machine, an Apple M4 Pro with macOS and PostgreSQL 18, which was busy with other work. So for small maps the table counts instructions, which do not depend on that. Medians of 15 runs, without what reading or writing the row takes by itself.

| | `hstore` | `bloodstore` |
|---|---|---|
| **200 maps of 1,000 pairs, uncompressed, outside their rows** | | |
| `m['key500']` | 95 ms | 3.7 ms |
| **Maps of five pairs, instructions for each** | | |
| `m['brand']` | 440 | 970 |
| `m -> 'brand'` | 410 | 730 |
| `update .. set m['size'] = '12'` | 940 | 3,800 |
| `update .. set m = m \|\| 'size=>12'` | 950 | 2,700 |

- **Reading** finds the value as `->` does, and then copies it into a text of its own. Each call from Postgres into Blood is guarded, and a subscript has two: one asks whether the subscript is NULL.
- **Assigning** makes a map of one pair, and then does what `||` does.

To see the first row yourself, run `aorta run --release`, and then:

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
