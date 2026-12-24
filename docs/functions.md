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

`aorta expand` prints the SQL that comes of it. `aorta expand --glue add_change` shows the Blood that Postgres's call goes through before it reaches your function `add_change`, one statement per line and with the place in your source above it. `--c` shows the C in front of that.

## Which type to write

| SQL | As an argument | As a result |
|---|---|---|
| `bool`, `int2`, `int4`, `int8`, `float4`, `float8` | `bool`, `i16`, `i32`, `i64`, `f32`, `f64` | the same |
| `text` | `view str` to read it or return a part of it, `str` to split it | `str` |
| `bytea` | `[u8]` | `Vec<u8>` |
| `date`, `time`, `timestamp`, `timestamptz`, `interval` | `aorta.Date`, `aorta.Time`, `aorta.Timestamp`, `aorta.TimestampTz`, `aorta.Interval` | the same |
| `uuid` | `std.Uuid` | the same |
| `numeric` | `aorta.Numeric` | the same, made with `cx.numeric_of(5)?` or `cx.numeric("1.19")?` |
| `int4range`, `int8range`, `numrange`, `daterange`, `tsrange`, `tstzrange` | `aorta.Range<i32>`, `<i64>`, `<aorta.Numeric>`, `<aorta.Date>`, `<aorta.Timestamp>`, `<aorta.TimestampTz>` | the same, made with `cx.range(.Inclusive(a), .Exclusive(b))?` |
| `jsonb` | `aorta.Jsonb` | the same, made with `cx.jsonb_of(x)?` or `cx.jsonb(text)?` |
| `inet` | `aorta.Inet`: `a.address()?`, `a.bits()?`, `a.text(cx)?` | the same, made with `cx.inet("10.0.0.0/8")?` |
| `point`, `box`, `lseg`, `line`, `circle` | `pgsys.Point`, `pgsys.BOX`, `pgsys.LSEG`, `pgsys.LINE`, `pgsys.CIRCLE` | the same |
| `timetz`, `macaddr`, `macaddr8`, `tid` | `pgsys.TimeTzADT`, `pgsys.macaddr`, `pgsys.macaddr8`, `pgsys.ItemPointerData` | the same |
| `oid`, `"char"` | `pgsys.Oid`, `i8` | the same |
| an array | see below | `Vec<T>`, `Vec<Option<T>>` if elements can be NULL |
| your own type | the struct or enum with `@pg.type`, `@pg.composite`, `@pg.enum` or `@pg.domain` | the same |
| nothing | | leave it out: `void` |
| rows | | a last parameter `row: T -> () fails E`, or a tuple `(A, B) -> ..` with `returns_table: "a, b"` |
| `bit`, `varbit`, `path`, `polygon`, multiranges, types of other extensions | `pgsys.Datum` with `@pg.arg(type: "varbit")`, for the functions of Postgres | `pgsys.Datum` with `@pg.fn(returns: "varbit")` |

**A procedure** has `@pg.fn(procedure)` and returns nothing. It takes the same parameters. Only if it commits, it takes a `mut p: aorta.Procedure` in place of an `aorta.Context`: [Procedures that commit](queries.md#procedures-that-commit).

**Arguments are lent.** A text, a list or a row stays where Postgres has it, and its texts too, also in an `Option`, an array, a composite or a type of your own. Reading one copies no text. (A value that Postgres keeps outside its row is fetched, once.) You write nothing for that, and Blood refuses to change or keep what is lent. To do that, make a copy, in one of two ways:

- `s.clone()`, where it is needed.
- `move` before the parameter, if the function always needs it: `move s: str`, `move words: Vec<str>`.

```blood
@pg.fn(immutable, parallel_safe)
pub fn with_first(words: [str], move first: str) -> Vec<str> {
    let all = [move first]
    for w in words { if w != "" { all.push(w.clone()) } }
    all
}
```

SQL has no numbers without a sign. A type that is not here is a mistake, which `aorta check` tells at your line.

**Another SQL type that is stored alike** can be named: `@pg.arg(type: "varchar") s: view str`, `@pg.fn(returns: "json")` with a `str`, `@pg.arg(type: "regclass") t: pgsys.Oid`. If it is stored differently, that is a mistake too.

**A value of any type** is an `aorta.Any`, and as many as the caller likes are a last parameter `[aorta.Any]`:

```blood
/// How many of the values are NULL.
@pg.fn(immutable, parallel_safe)
pub fn count_nulls(all: [aorta.Any]) -> i64 {
    let n: i64 = 0
    for a in all { if a.is_null() { n += 1 } }
    n
}
```

```sql
select count_nulls(1, null, 'x', now()), count_nulls(variadic array[1, null]);
```

`a.oid` is its type, `a.get<i32>()?` the value if it is an `i32`, and `a.text(cx)?` what SQL writes for it. The function is called for a NULL, and asks `a.is_null()`. `@pg.arg(type: "anyelement") x: aorta.Any` takes one of SQL's polymorphic types. For `"anyarray"`, `x.elements()?` gives its elements as `[aorta.Any]`.

**Any other type**, such as `inet`, `record` or `anyelement`, is a `pgsys.Datum`, and you say which: `@pg.arg(type: "anyelement") x: pgsys.Datum`. It is a bare word: you decide how to read it, with `pgsys`. A row, whatever its type, is opened by `aorta.Tuple.open(cx, x)?`, which has its columns by name ([`tuple.blood`](../runtime/aorta/tuple.blood)).

## Arrays

| Write | For |
|---|---|
| `[f64]`, `[i32]`, `[aorta.Date]` | Numbers and dates without NULL. A view of Postgres's memory: nothing is copied. A NULL element is an error. |
| `[str]`, `[Option<str>]`, `[Kind]` | A list that is made for the call, with or without NULL. Simple, and good for short arrays. |
| `[f64; 3]` | An array of three. Any other length is an error for the caller. |
| `aorta.Array<T>`, such as `aorta.Array<aorta.Text>` | A handle. You read what you need: `items.len()?`, `items.get(i)?`, `items.dims()?`. For long arrays, for more than one dimension, and to give the array back. |

A last parameter with `@pg.arg(variadic)`, such as `@pg.arg(variadic) all: [f64]`, takes the elements one by one: `most(1, 3.5, 2)`.

A result `Vec<[T; 2]>` is an array of two dimensions. The length of a row is in its type, so rows cannot differ.

## Dates and times

`aorta.TimestampTz`, `Timestamp`, `Time` and `Date` are plain numbers, as Postgres stores them. You can compare and sort them, and reckon with the number inside:

| Type | Field | Counts |
|---|---|---|
| `aorta.TimestampTz` | `us: i64` | microseconds since 2000-01-01 00:00 in **UTC** (not since 1970) |
| `aorta.Timestamp` | `us: i64` | microseconds since 2000-01-01 00:00, wherever that is |
| `aorta.Date` | `days: i32` | days since 2000-01-01 |
| `aorta.Time` | `us: i64` | microseconds since midnight |
| `aorta.Interval` | `us: i64`, `days: i32`, `months: i32` | each for itself, because days and months have no fixed length |

```blood
/// Hours from one time to another. NULL if one is infinite.
@pg.fn(immutable, parallel_safe)
pub fn hours_between(a: aorta.TimestampTz, b: aorta.TimestampTz) -> Option<f64> {
    if a.is_finite() && b.is_finite() { .Some((b.us - a.us).to_f64() / 3.6e9) } else { .None }
}

/// The first day of the month.
@pg.fn(immutable, parallel_safe)
pub fn month_start(d: aorta.Date) -> aorta.Date {
    let day = d.to_std() ?? return d
    aorta.Date.from_std(std.time.Date { day: 1, ..day })
}
```

- **`infinity`** is a value too: the largest number, and `-infinity` the smallest. Ask `t.is_finite()` before you reckon. `aorta.TimestampTz.infinity()` and `minus_infinity()` make them.
- **`to_std`** gives Blood's own type, with year, month and day for a date, and `.None` for an infinity. `from_std` is the way back. `t.date()` is the day of a `Timestamp`.
- **Local time** depends on the setting `TimeZone` and on the rules of the zone, which Postgres knows. Let its functions do it: `timestamp(timestamptz)` gives the local time in the session's zone, and `timestamptz(timestamp)` goes back. For another zone they are `timezone(text, timestamptz)` and `timezone(text, timestamp)`. A function that does this is `stable`, not `immutable`.

```blood
/// When the day of `t` begins, where the user of the session is.
@pg.fn(stable, parallel_safe)
pub fn day_of(cx: aorta.Context, mut found: aorta.Cache<aorta.Functions>, t: aorta.TimestampTz) -> Option<aorta.TimestampTz> needs { aorta.Mem } fails { aorta.Error } {
    if !t.is_finite() { return .None }
    let to_local = found.function(cx, "pg_catalog.timestamp(timestamptz)")?
    let to_absolute = found.function(cx, "pg_catalog.timestamptz(timestamp)")?
    let local: Option<aorta.Timestamp> = to_local.call((t,))?
    let midnight = (local ?? return .None).date()
    to_absolute.call((aorta.Timestamp { us: midnight.days.to_i64() * 86400000000 },))?
}
```

`found` keeps the two functions from row to row: [Calling a function of SQL](server.md#calling-a-function-of-sql).

## Text and other long values

| Write | You get |
|---|---|
| `s: view str` | The text where Postgres has it. Read it, compare it, call `to_owned()` on what you keep. |
| `t: aorta.Text` | A handle, for which nothing is read. `t.size()?` does not fetch a value that is stored elsewhere, and `t.slice(cx, 0, 10)?` gives ten characters. `t.bytea().slice(cx, at, 65536)?` gives bytes, and of a value stored elsewhere without compression it fetches only these. |

`aorta.Bytea`, `aorta.Varchar`, `aorta.BpChar` and `aorta.Name` are handles too. A function that uses a handle `needs { aorta.Mem }`.

**The order of texts** depends on the collation. `<` in Blood compares bytes, which is the collation `"C"`. For the order that the caller of your function has, take an `aorta.Collation`. SQL does not see that parameter: Postgres finds the collation from the arguments, a `COLLATE` in the query, or the column of an index.

```blood
/// The one that comes later in the alphabet.
@pg.fn(immutable, parallel_safe)
pub fn later_word(a: view str, b: view str, c: aorta.Collation) -> str needs { aorta.Mem } fails { aorta.Error } {
    if c.compare(a, b)? >= 0 { a.to_owned() } else { b.to_owned() }
}
```

```sql
select later_word('a', 'B' collate "C"), later_word('a', 'B' collate "en-x-icu");
```

`compare` agrees with `<`, `=` and `>` of SQL, also where a collation calls different texts equal. If two arguments have different collations and the query does not choose, it fails as they do, with 42P22. `c.oid` is for functions of Postgres, such as `f.collated(c.oid)`. The functions of a set and of an aggregate can take one too. A trigger is given none, so it names one: `aorta.Collation.database()`.

## A type of your own

Write what a value looks like to a function that reads it: numbers, `view str` for text, and `[T]` for a list. Beside it, write the struct that owns the same fields, which is what a function makes. In SQL they are one type.

```blood
/// A walk: its name and how high each step is.
@pg.type(owned: NewWalk) @pg.ordered @pg.hashed
@derive(Copy) pub struct Walk { pub heights: [f64], pub name: view str }
pub struct NewWalk { pub heights: Vec<f64>, pub name: str }

/// `pass 1 5 3`
impl aorta.Parse for NewWalk {
    fn parse(text: str) -> NewWalk fails { aorta.Error } {
        let words = text.split(" ")
        NewWalk { name: words[0].clone(), heights: [std.num.parse_f64(w) ?? fail aorta.bad_input("walk", text) for w in words[1..]] }
    }
}
impl aorta.Print for Walk {
    fn print(w: Walk) -> str { "${w.name}${std.text.join([" $h" for h in w.heights], "")}" }
}

@pg.fn(immutable, parallel_safe)
pub fn highest(w: Walk) -> Option<f64> {
    let top: Option<f64> = .None
    for h in w.heights { if h > (top ?? h - 1.0) { top = .Some(h) } }
    top
}
@pg.fn(immutable, parallel_safe)
pub fn back(w: Walk) -> NewWalk { NewWalk { name: w.name.to_owned(), heights: [w.heights[w.heights.len() - 1 - i] for i in 0..w.heights.len()] } }
```

```sql
select highest('pass 1 5 3'), back('pass 1 5 3');
```

- **Take a `Walk`.** Its fields are views of Postgres's memory. Nothing is copied, however long the value is. The exception is a short value with a list of numbers larger than a byte: up to 126 bytes are copied, to align them.
- **Return a `NewWalk`**, or a `Walk` that you were given. One that is unchanged is not copied.
- **To make a large value, or many**, write it where Postgres will read it. aorta makes a `WalkBuilder` with a method for each field:

  <!-- more -->
  ```blood
  @pg.fn(immutable, parallel_safe)
  pub fn raised(cx: aorta.Context, w: Walk, by: f64) -> aorta.Made<Walk> from { cx } needs { aorta.Mem } fails { aorta.Error } {
      let b = Walk.builder(cx, 8 * w.heights.len() + w.name.len())?
      b.heights_in_place(w.heights.len()) { h => for i in 0..h.len() { h[i] = w.heights[i] + by } }?
      b.name(w.name)?
      b.name("!")?
      b.finish()?
  }
  ```

  The number is a guess at the bytes of all texts and lists. Texts and lists are written in the order of the fields, and each call adds to the field. Numbers can be set at any time.
- **`@pg.ordered` and `@pg.hashed`** give it `<`, `=` and the rest, `order by`, and indexes. The order is that of the fields.
- **To read a part of a large value**, take an `aorta.Stored<Walk>`. All fields but the last are in `w.head`, and `w.text(cx, 0, 10)?` fetches a part of the last. So put what is searched first, and what is large last. [`lookup.blood`](../examples/bloodstore/src/lookup.blood) finds one key in a map that way.
- **A modifier**, as in `walk(3)`, is one more `impl` on the struct that is made. `modifier` makes a number of what is in the parentheses, and Postgres stores that with the column. `fit` gets every value that goes in there.

<!-- with:
@pg.test pub fn walks() needs { aorta.testing.Server } fails { aorta.Error } {
    assert aorta.testing.Server.rows("select highest('pass 1 5 3'), back('pass 1 5 3'), raised('pass 1 5 3', 2)")? == [["5", "pass 3.0 5.0 1.0", "pass! 3.0 7.0 5.0"]]
}
-->
<!-- more -->
```blood
/// `walk(3)`: a walk of 3 steps.
impl aorta.Modified for NewWalk {
    fn modifier(words: [str]) -> i32 fails { aorta.Error } { std.num.parse_i32(words[0]) catch { _ => fail aorta.bad_input("walk", words[0]) } }
    fn words(m: i32) -> str { "$m" }
    fn fit(move w: NewWalk, m: i32, explicit: bool) -> NewWalk fails { aorta.Error } {
        if w.heights.len() == m.to_u64() { return w }
        fail aorta.Error.new(pgsys.ERRCODE_DATA_EXCEPTION, "expected $m steps, not ${w.heights.len()}")
    }
}
```

`explicit` is true if the user wrote a cast, as in `w::walk(3)`: SQL's own types cut a value off then, and refuse it otherwise.

Two other kinds of struct are types too. With `@repr(C) @derive(Copy)`, numbers alone are stored with a fixed size, as in [`version`](../examples/version). With `@derive(bind.Pack)` a struct can hold anything, such as a `Map`, but every use of a value unpacks all of it. Both have one trait for text, `aorta.InOut`.

## Aggregates

An aggregate is a struct, the state, and methods with fixed names. SQL's name for it is that of the struct in snake case, or `name:`.

```blood
/// The longest time between two rows: `longest_gap(at order by at)`.
@pg.aggregate(immutable, parallel_safe)
@derive(Copy) pub struct LongestGap { last: aorta.TimestampTz, longest: i64 }

pub fn LongestGap.start() -> LongestGap { LongestGap { last: aorta.TimestampTz.minus_infinity(), longest: -1 } }
pub fn LongestGap.step(mut s: LongestGap, at: aorta.TimestampTz) {
    if s.last.is_finite() { s.longest = std.num.max(s.longest, at.us - s.last.us) }
    s.last = at
}
pub fn LongestGap.finish(s: LongestGap) -> Option<aorta.Interval> { if s.longest < 0 { .None } else { .Some(aorta.Interval { us: s.longest }) } }
```

| Method | Needed | What it does |
|---|---|---|
| `start() -> T` | unless the struct is `Copy` and has only numbers, `bool` and arrays of those: all are 0 then | The state before the first row |
| `step(mut s: T, ..)` | yes | Adds a row. What comes after `s` are the arguments of the aggregate |
| `finish(s: T, ..) -> R` | yes | The result, also for no rows at all. What comes after `s` is given once for the group, before `within group` |
| `combine(mut s: T, other: T)` | for parallel plans | Adds what another worker has. A state that is not `Copy` needs `@derive(bind.Pack)` for it |
| `inverse(mut s: T, ..)` | no | Takes a row out again, which makes a moving window fast. It may return `false` for "I cannot": Postgres starts the window again |

- **`step`, `finish` and the others are functions like any other**: they can take `cx: aorta.Context`, have `needs` and fail. SQL sees nothing of that.
- **NULL.** A row with a NULL is skipped, unless that parameter of `step` is an `Option`.
- **A state** that is `Copy` stays where Postgres has it. Any other, with a `Vec` or a `Map`, is a normal value of Blood, dropped with its group.
- **`immutable`, `stable`, `volatile`** say what the result depends on, as for a function: `stable` if `step` or `finish` reads a setting, such as `TimeZone`, or a table. That goes on `step` and `finish`. Postgres marks every aggregate itself as immutable, its own too, and never evaluates one ahead of the query, so nothing goes wrong if you leave it out.
- **The other options** are `name:`, `schema:`, `parallel_safe` (with `parallel_restricted` and `parallel_unsafe`), `space: 1000` for the bytes that you expect one state to take, `sort_operator: "pg_catalog.<"` for an aggregate that is the first of an order, as `min` is (an operator of yours needs no schema), `hypothetical` for a hypothetical set, and `requires:`.

[`stats`](../examples/stats) has one of each kind.

## jsonb

`doc.read()?` gives an `aorta.Json`, an enum to match on. It lies over Postgres's bytes: nothing is parsed, and a key is found by halving. A document that is compressed or stored elsewhere is fetched first, once for each `read`:

```blood
/// The city in an address, wherever it is written.
@pg.fn(immutable, parallel_safe)
pub fn city(doc: aorta.Jsonb) -> Option<str> needs { aorta.Mem } fails { aorta.Error } {
    let place = doc.read()?
    match place.get("city")? {
        .Some(.Text(name)) => .Some(name.to_owned())
        .Some(.Object(o)) => match o.get("name")? { .Some(.Text(name)) => .Some(name.to_owned()), _ => .None }
        _ => .None
    }
}
```

A number keeps all its decimals: `n.text()`, `n.to_f64()`, or `n.to_i64()`, which is `.None` for a fraction. `a.equals(b)?` compares two values as `=` does in SQL, so 1.0 equals 1, and `j.text()?` is what SQL prints.

To make one, put values into an `aorta.NewObject` or push them to an `aorta.NewList`. `cx`, an `aorta.Context`, is a parameter that SQL does not see:

```blood
/// {"name": "x", "count": 5, "ok": true}
@pg.fn(stable)
pub fn state(cx: aorta.Context, name: view str, count: Option<i64>) -> aorta.Jsonb from { cx } needs { aorta.Mem } fails { aorta.Error } {
    let o = aorta.NewObject.new()
    o.put("name", name)
    o.put("count", count)
    o.put("ok", true)
    cx.jsonb_of(o)?
}
```

- **What can be put:** `bool`, `i16`, `i32`, `i64`, `f64`, `str`, an `Option` of these with null for `.None`, any part of another `jsonb`, and objects and lists. Each is copied. A number that you write yourself needs its type: `o.put("count", 5i64)`.
- **It is what `to_jsonb` makes.** Every `i64` is exact. NaN and the infinities are no numbers in JSON, and become texts.
- **A type of your own** goes in once it is `aorta.IntoJson`: build an object in `write`, and `aorta.IntoJson.write(o, mut to)`.
- `part.jsonb(cx)?` makes a `jsonb` of any part of a document. `cx.jsonb(text)?` reads JSON text, for example what `std.json.encode` makes of a struct with `@derive(std.Json)`.

Documents are made of others in the same way. This keeps what is there, and adds a key:

```blood
/// The document with the time of the change in it.
@pg.fn(immutable, parallel_safe)
pub fn marked(cx: aorta.Context, doc: aorta.Jsonb, at: i64) -> aorta.Jsonb from { cx } needs { aorta.Mem } fails { aorta.Error } {
    let o = aorta.NewObject.new()
    if doc.read()? is .Object(old) { for i in 0..old.len() { if old.entry(i)? is .Some((key, value)) { o.put(key, value) } } }
    o.put("changed", at)       // of two with the same key, the last counts
    cx.jsonb_of(o)?
}
```

[`patch`](../examples/patch) merges documents and compares them.

## Examples

[`shop`](../examples/shop): enums, composites, domains. [`tags`](../examples/tags): arrays. [`patch`](../examples/patch): `jsonb`. [`words`](../examples/words): rows. [`numbers`](../examples/numbers): one row at a time. [`stats`](../examples/stats): aggregates. [`version`](../examples/version): types of your own. [`stamps`](../examples/stamps): triggers. For hooks and other callbacks, see [callbacks](callbacks.md).
