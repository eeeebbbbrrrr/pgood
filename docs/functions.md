# Functions and their types

`@pg.fn` before a function makes it one of SQL. The types that you write in Blood decide the types in SQL, so there is nothing else to declare:

```blood
/// How much a price is with tax.
@pg.fn(immutable, parallel_safe)
pub fn with_tax(price: f64, rate: Option<f64>) -> f64 { price * (1.0 + (rate ?? 0.2)) }
```

```sql
select with_tax(10, 0.1), with_tax(10, null);
```

- **The comment becomes the comment in SQL.** `///` above a function, a type, an aggregate or a set is what `\df+` and `\dT+` show.
- **`Option` is NULL.** If no argument is an `Option`, Postgres does not call the function for a NULL, and the result is NULL. If one is, the function sees `.None` for it, and a NULL for another argument is an error.
- **Options** go in the parentheses: `immutable`, `stable`, `parallel_safe`, `name: "other_name"`, `cost: 10`. If a file has the same for most functions, say it once, above the namespace. A function that says otherwise keeps its own word:

```blood
@pg.defaults(immutable, parallel_safe)
namespace geo
```

`pgood expand` prints the SQL and the glue that come of it.

## Which type to write

| SQL | As an argument | As a result |
|---|---|---|
| `bool`, `int2`, `int4`, `int8`, `float4`, `float8` | `bool`, `i16`, `i32`, `i64`, `f32`, `f64` | the same |
| `text` | `view str` to read it, `str` to split it or keep parts | `str` |
| `bytea` | `[u8]` | `Vec<u8>` |
| `date`, `time`, `timestamp`, `timestamptz`, `interval` | `pgood.Date`, `pgood.Time`, `pgood.Timestamp`, `pgood.TimestampTz`, `pgood.Interval` | the same |
| `uuid` | `std.Uuid` | the same |
| `jsonb` | `pgood.Jsonb` | the same, made with `cx.jsonb(text)?` |
| `oid`, `"char"` | `pgsys.Oid`, `i8` | the same |
| an array | see below | `Vec<T>`, `Vec<Option<T>>` if elements can be NULL |
| your own type | the struct or enum with `@pg.type`, `@pg.composite`, `@pg.enum` or `@pg.domain` | the same |
| nothing | | leave it out: `void` |
| rows | | a last parameter `row: T -> () fails E`, or a tuple `(A, B) -> ..` with `returns_table: "a, b"` |

SQL has no numbers without a sign. A type that is not here is a mistake, which `pgood check` tells at your line.

**Another SQL type that is stored alike** can be named: `@pg.arg(type: "varchar") s: view str`, `@pg.fn(returns: "json")` with a `str`, `@pg.arg(type: "regclass") t: pgsys.Oid`. If it is stored differently, that is a mistake too.

**Any other type**, such as `numeric`, `record` or `anyelement`, is a `pgsys.Datum`, and you say which: `@pg.arg(type: "anyelement") x: pgsys.Datum`. It is a bare word: you decide how to read it, with `pgsys`. A row, whatever its type, is opened by `pgood.Tuple.open(cx, x)?`, which has its columns by name ([`tuple.blood`](../runtime/pgood/tuple.blood)).

## Arrays

| Write | For |
|---|---|
| `[f64]`, `[i32]`, `[pgood.Date]` | Numbers and dates without NULL. A view of Postgres's memory: nothing is copied. A NULL element is an error. |
| `[str]`, `[Option<str>]`, `[Kind]` | A list that is made for the call, with or without NULL. Simple, and good for short arrays. |
| `pgood.Array<T>`, such as `pgood.Array<pgood.Text>` | A handle. You read what you need: `items.len()?`, `items.get(i)?`, `items.dims()?`. For long arrays, for more than one dimension, and to give the array back. |

A result `Vec<[T; 2]>` is an array of two dimensions. The length of a row is in its type, so rows cannot differ.

## Text and other long values

| Write | You get |
|---|---|
| `s: view str` | The text where Postgres has it. Read it, compare it, call `to_owned()` on what you keep. |
| `t: pgood.Text` | A handle, for which nothing is read. `t.size()?` does not fetch a value that is stored elsewhere, and `t.slice(cx, 0, 10)?` fetches a part. |

`pgood.Bytea`, `pgood.Varchar`, `pgood.BpChar` and `pgood.Name` are handles too. A function that uses a handle `needs { pgood.Mem }`.

## jsonb

`doc.read()?` gives a `pgood.Json`, an enum to match on. It lies over Postgres's bytes: nothing is parsed, and a key is found by halving. A document that is compressed or stored elsewhere is fetched first, once for each `read`:

```blood
/// The city in an address, wherever it is written.
@pg.fn(immutable, parallel_safe)
pub fn city(doc: pgood.Jsonb) -> Option<str> needs { pgood.Mem } fails { pgood.Error } {
    let place = doc.read()?
    match place.get("city")? {
        .Some(.Text(name)) => .Some(name.to_owned())
        .Some(.Object(o)) => match o.get("name")? { .Some(.Text(name)) => .Some(name.to_owned()), _ => .None }
        _ => .None
    }
}
```

A number keeps all its decimals: `n.text()`, `n.to_f64()`, or `n.to_i64()`, which is `.None` for a fraction. To make a `jsonb`, write JSON text, for example with `std.json.encode`, and call `cx.jsonb(text)?`, where `cx: pgood.Context` is a parameter that SQL does not see.

## Examples

[`shop`](../examples/shop): enums, composites, domains. [`words`](../examples/words): rows. [`numbers`](../examples/numbers): one row at a time. [`stats`](../examples/stats): aggregates. [`version`](../examples/version): types of your own. [`stamps`](../examples/stamps): triggers. For hooks and other callbacks, see [callbacks](callbacks.md).
