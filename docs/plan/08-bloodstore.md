# 08. The proving ground: `bloodstore`

`bloodstore` is an hstore equivalent written in Blood. Its SQL type, of the same name, maps text keys to text values, with its own storage format, functions, operators and indexes. It does what contrib `hstore` does and aims to beat it in two measured places. It serves R19: if Aorta can express it cleanly, it can express most extensions that add a type.

It is an example extension in `examples/bloodstore/`, not part of the libraries. The name differs from `hstore`, so it can be installed beside `hstore` and compared.

**Evidence.** Contrib source: `contrib/hstore` in Postgres 16.9. Measurements: Debian's Postgres 17.12 on Linux arm64 in a VM, one run each, so ratios matter and milliseconds do not. **RAN**, **VERIFIED** and **ASSUMED** mean what they mean in [00](00-architecture.md). The code is in [`examples/bloodstore`](../../examples/bloodstore).

## 1. Where hstore can be beaten

| | contrib `hstore` | `bloodstore` |
|---|---|---|
| Read one key from a large value | Detoasts the whole value. Keys and values alternate in the string area, so a search needs all of it. | Reads the head, then one value |
| `@>` through GIN | Always rechecks. The index stores keys and values separately and cannot tell which belong together (VERIFIED, `gin_consistent_hstore`). | Stores pairs. No recheck unless a pair was too long to store. |
| GIN fast scan | No `triconsistent` function (VERIFIED) | Has one |
| Old on-disk format | Every access checks for it (`hstoreUpgrade`) | None |

**Measured (RAN):**

- **Large values.** 200 rows of about 970 kB each, 1,000 keys, stored out of line and uncompressed. `h -> 'key500'` took 60 ms and `h ? 'key500'` 45 ms. Fetching a 20 kB head and a 960-byte value with `substr` from `bytea` of the same size took 5 ms. That stands in for `bloodstore`'s access pattern; it does no parsing.
- **False matches.** 300,000 rows where `status` and `prev` share the same three values. For `h @> 'status=>open, prev=>done'` hstore's GIN index returned 66,668 rows, and the recheck threw away half. A GIN index over `key=value` strings returned exactly the 33,334 that match. Total time was 25 ms against 9 ms.

What will not be better: small inline values, where both are a binary search over a few bytes, and index size. Pairs are more distinct than keys and values apart, so the pair index should be larger. STORE-P3 measures it.

## 2. Storage

```text
varlena length      4 bytes, Postgres's, or 1 for a small map in a row
form                1 byte, Aorta's
ends' length        u32
key ends            u32 × count     offset of each key's end, from the start of the keys
value ends          u32 × count     offset of each value's end, from the start of the values; top bit set means NULL
keys                all key bytes, sorted
values              all value bytes, in key order
```

- **Eight bytes of overhead per pair**, the same as hstore.
- **Keys sort by length, then bytes**, as in hstore. Most steps of a binary search then compare two integers and never touch the key.
- **Everything a search needs comes first.** For a toasted value, `->` reads a 2 kB slice. If the lengths go on after that, it reads up to their end, and then the keys. Then it reads one value. `?` stops after the keys. A map that is in its row is read there.
- **Compression.** With `pglz`, Postgres can fetch only enough compressed data to cover a slice. With `lz4` it decompresses all of it for any piece (VERIFIED, `detoast_attr_slice`), so Aorta then asks for all of it, once. So the gain is largest for uncompressed values, then `pglz`. The README says so and shows `ALTER TABLE .. SET STORAGE EXTERNAL`.
- **When not to slice.** A function that touches most of the value, such as `bloodstore_out` or `||`, detoasts once. Slicing is only for lookups on toasted values.
- **Duplicate keys:** the first wins. hstore's documentation does not promise which one is kept, so comparisons with it leave duplicates out.
- **Text is UTF-8**, whatever the encoding of the database.
- **The binary protocol has hstore's form**, not this one, so a driver that reads hstore reads `bloodstore`. `recv` takes keys in any order and checks bounds, NULL keys and UTF-8. A malformed value is an ERROR, never a trap.

Aorta lays out a struct of views like this (03, section 9.2), so the source has only the two fields. The lengths are a `[u8]` and not a `[u32]`: a small map in a row has a header of one byte, and Postgres would have to copy it to an aligned place.

## 3. What it looks like

```blood
@pg.type(name: "bloodstore", owned: NewStore) @pg.ordered @pg.hashed
@derive(Copy) pub struct Store { pub ends: [u8], pub text: view str }
pub struct NewStore { pub ends: Vec<u8>, pub text: str }

@pg.fn(name: "hs_contains", immutable, parallel_safe) @pg.operator(name: "@>", commutator: "<@", restrict: "contsel", join: "contjoinsel")
pub fn contains(a: Store, b: Store) -> bool { a.contains(b) }

/// Of a large map, fetches the lengths, the keys and one value.
@pg.fn(name: "fetchval", immutable, parallel_safe) @pg.operator(name: "->")
pub fn value_of(cx: aorta.Context, m: aorta.Stored<Store>, key: view str) -> Option<view str> from { cx, m } needs { aorta.Mem } fails { aorta.Error } { .. }
```

The parsing, search, merge and comparison code works on byte slices and needs no services. Its tests are ordinary ones and need no server. A merge gives the runs of pairs that stay (`Runs`); only writing them is done in a server, straight into the result.

## 4. SQL surface

Names follow hstore with `bloodstore` in place of `hstore`, so a query moves over by changing the type. That includes `fetchval`, `exist` and `hs_concat`; the types of their arguments keep them apart from hstore's.

| Group | Contents |
|---|---|
| I/O | text in and out in hstore's syntax, binary send and receive |
| Construct | from two texts, a text array, two arrays, a record |
| Read | `->` with a key or an array, `?`, `?&`, `?|`, `akeys`, `avals`, `skeys`, `svals`, `each`, `slice`, `slice_array`, `%%`, `%#`, `defined` |
| Change | `||`, `-` with a key, an array or a map |
| Test | `@>`, `<@`, `=`, `<>` and a total order for btree |
| Convert | to `json` and `jsonb`, strict and loose; casts; `populate_record` and `#=` |
| Subscripts | `m['key']`, reading and assigning |

Left out: hstore's deprecated `@` and `~`, its second names (`isexists`, `isdefined`, `tconvert`), and `hstore_version_diag`.

`jsonb` goes through a short function in SQL, over `bloodstore_to_json`. A map from a record and `populate_record` are STABLE, not IMMUTABLE as in hstore: the output and input functions of the columns can be. `slice_array` gives a plain list, where hstore keeps the shape of a two-dimensional list of keys. The order has the usual names `<` to `>=`, where hstore has `#<#` to `#>=#`.

One addition: `bloodstore_agg(text, text)`, an aggregate with a combine function, so it runs in parallel. hstore has none (VERIFIED, its install script). Of a key that a group has twice, the first that was read counts, so in a parallel plan that can be either.

## 5. Indexes

| Index | Class | Supports |
|---|---|---|
| GIN, default | `bloodstore_ops` | `@>`, `?`, `?&`, `?|` |
| GIN | `bloodstore_pair_ops` | `@>` only; smaller |
| GiST | `bloodstore_gist_ops(siglen)` | the same four, as signatures; always rechecks; the default for GiST, with 16 bytes |
| btree | `bloodstore_btree_ops` | equality and order |
| hash | `bloodstore_hash_ops` | equality, with the 64-bit seeded form |

**GIN entries** are `bytea` with a tag byte:

| Entry | Bytes | Exact |
|---|---|---|
| key | `k`, key | yes, up to the limit |
| pair | `p`, key, a zero byte, value | yes, up to the limit |
| null value | `n`, key | yes, up to the limit |
| long | `h`, then a 128-bit hash of the entry above | no: recheck |

The limit is 64 bytes. No text in Postgres has a zero byte, and `recv` refuses one, so two pairs never give the same entry. The class has only `triconsistent`, which GIN also uses where it would call `consistent`. It says "maybe", and so asks for a recheck, only if the query produced a hashed entry. When it does not, the executor never touches `m`, so a large value is not even detoasted.

An empty query map matches every row, so `m @> ''` needs GIN's search mode for all rows. hstore handles this case, and it is easy to forget.

A custom index access method is **not** part of `bloodstore`. GIN and GiST fit this problem. Index access methods are proven by their own example (07, section 5.5).

## 6. What this example proves

| Requirement | Proved by |
|---|---|
| R2, R12 | operators with commutators and selectivity, casts, five operator classes, an aggregate, all from annotations |
| R3, R17 | bad input reports a position; long loops can be canceled |
| R4 | GIN and GiST support functions take `internal` arguments |
| R5, R6 | lookups that copy only the result; sliced TOAST reads; building a value in place |
| R8 | one source tree on 15 to 19 |
| R11, R13 | subscripting is a callback table (`SubscriptRoutines`) that Postgres gets from a handler function |
| R18 | the suite runs on Linux and macOS |

Subscripts are the awkward one: a handler gives a table with two functions, the second of which fills in more of them for the evaluator. All of them are layers like any other, in [`subscripts.blood`](../../examples/bloodstore/src/subscripts.blood). It needs `pgsys.Raw`, because the nodes of the parser and the step of the expression are read and written as C has them. `m['key']` finds a value as `->` does, without a copy of the map. Assigning writes a new map as `||` does.

## 7. Testing

1. **hstore is the oracle.** A test server has both types. Generated maps, including empty ones, nulls, empty strings, quotes, multibyte text and long keys, go through both. Every shared function and operator must agree. This finds more than any hand-written list.
2. **hstore's own regression file**, with names changed. Postgres's license is the one Aorta uses. Differences are listed with a reason. **RAN by hand on 18.7**, without the parts on GIN and GiST: apart from subscripts, maps of records, which came later, `#>#` and the shape of `slice_array`, the output is the same.
3. **Index against sequential scan.** For each operator and index, the same rows come back with `enable_seqscan` on and off.
4. **Malformed binary input** through `bloodstore_recv`, mutated at random: an ERROR or a valid value, never a crash.
5. **Pure tests** for the parser and search, with Blood's property testing.
6. **Benchmarks** against hstore: the two cases in section 1, small inline values, index build time and index size. Results are published even where hstore wins.

## 8. Probes

| ID | Question | Expected | If not |
|---|---|---|---|
| STORE-P1 | Can 03's flat types describe a head, two arrays and bytes, read in place? | **RAN: yes**, once `FlatRef` gained `rest` ([`flat`](https://github.com/eeeebbbbrrrr/aorta/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/types/flat)) | a hand-written view over `[u8]`, with no `Raw` |
| STORE-P2 | Does the sliced lookup keep its advantage once parsing is included, for `EXTERNAL`, `pglz` and `lz4`? | **RAN on 18, Debian x86-64**, 200 maps of 970 kB, medians of nine: `->` takes 4.6 ms with `EXTERNAL` against hstore's 45, and `?` 3.4 against 45. With `lz4` 16 against 20, because Postgres decompresses all of a value for any part of it. In a column that can be compressed with `pglz` 5.8 against 47, which is too fast for data that was: Postgres seems to have given up on both, so `pglz` is not measured. For 1,000,000 small maps `->` takes 129 against 113, `?` 106 against 107 and `@>` 128 against 126 (03 section 12.2 says why) | detoast fully under `lz4` |
| STORE-P3 | How large is the pair index, and where should the hash limit be? | **RAN on 18.7**, 300,000 maps of four pairs: 44 MB, 43 for `bloodstore_pair_ops`, and 39 for hstore. Built in 3.2, 2.8 and 3.1 s. Other limits than 64 were not tried | make `bloodstore_pair_ops` the recommendation for `@>` |
| STORE-P4 | Can the contracts express `SubscriptRoutines`? | **RAN: yes**, with the nodes and steps read raw (section 6) | |

## 9. Work items

| ID | Work | Depends on | Accepted when |
|---|---|---|---|
| STORE-W1 | Format, parser, search and merge as pure Blood | STORE-P1 | done: pure tests pass; malformed input never traps |
| STORE-W2 | Type, I/O, functions, operators, casts | STORE-W1, TYPES-W13, CODEGEN-W7 | **done**: agrees with hstore on generated input, five majors |
| STORE-W3 | btree and hash classes, `bloodstore_agg` | STORE-W2, CODEGEN-W8 | done: `amcheck` is clean; parallel and serial aggregates agree |
| STORE-W4 | GIN and GiST classes, on generated bindings | STORE-W2, API-21 | **done**: index and sequential scans agree; no recheck for short pairs |
| STORE-W5 | Sliced lookups | STORE-W2, TYPES-W4 | **done**: STORE-P2's gain holds |
| STORE-W6 | Subscripting | STORE-W2, RULES-W7 | **done** on five majors: reading, assigning and every mistake agree with hstore, on generated maps, also in PL/pgSQL |
| STORE-W7 | Benchmarks and README | STORE-W3 to STORE-W6 | **done**: [the README](../../examples/bloodstore/README.md) has results for every case in section 7, and for subscripts |

pgrx's own examples stay the smaller cases, listed in [05, section 14](05-postgres-api.md#14-parity-with-pgrx).
