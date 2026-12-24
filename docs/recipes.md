# Recipes

Five things that most extensions need, each complete enough to copy. All of them are compiled and run by the tests of PGOOD.

Where `pgood` has no shorter way, they call Postgres's own functions, as C does. For everything that is named here, `pgood show NAME` says more, and the [reference](reference.md) has all of `pgood`.

Code that calls `pgapi` or `pgsys` needs `ffi: Ffi {}` in `package.blood`. `pgood new` leaves it out on purpose: without it, Blood refuses all code in your package that follows a raw pointer. Add it when you first call Postgres yourself.

## A setting

`SET shop.max_rows = 10`, or a line in `postgresql.conf`. Postgres's own word for a setting is GUC.

```blood
pub enum Rounding { Up, Down, @pg.label("bank", also: ["even"]) Bank }

@pg.settings pub service Settings {
    /// How many rows a list may have.
    @pg.guc(default: 100, min: 1, max: 1000000) fn max_rows() -> i32;
    /// How long to wait for a price. -1 waits without an end.
    @pg.guc(default: "30s", off: -1) fn patience() -> Option<std.time.Duration>;
    /// Memory for the cache of prices.
    @pg.guc(default: "64MB", min: "1MB") fn cache_size() -> pgood.Size;
    @pg.guc(default: .Bank) fn rounding() -> Rounding;
    /// Where the lists go.
    @pg.guc(default: "/srv/lists", check: absolute, suset) fn directory() -> str;
}
pub fn absolute(new: view str) fails { pgood.Error } {
    if !new.starts_with("/") { fail pgood.Error { state: pgsys.ERRCODE_INVALID_PARAMETER_VALUE, message: "\"$new\" is not an absolute path", hint: "Begin it with a /." } }
}

@pg.fn pub fn most() -> i32 needs { Settings } { Settings.max_rows() }
```

<!-- with:
@pg.test pub fn a_setting() needs { pgood.testing.Server } fails { pgood.Error } {
    assert pgood.testing.Server.value("select most()")? == "100"
    pgood.testing.Server.run("set recipes.max_rows = 7; set recipes.patience = '2min'; set recipes.cache_size = '1.5GB'; set recipes.rounding = even")?
    assert pgood.testing.Server.value("select most()")? == "7"
    assert pgood.testing.Server.value("show recipes.rounding")? == "bank"
    assert pgood.testing.Server.error("set recipes.max_rows = 0")?.sqlstate() == "22023"
    assert pgood.testing.Server.error("set recipes.max_row = 7")?.sqlstate() == "42602"
    assert pgood.testing.Server.error("set recipes.directory = 'x'")?.hint == "Begin it with a /."
}
-->

The comment is what `pg_settings` shows. The name starts with the name of the extension, or with `@pg.settings(prefix: "..")`. A name with that prefix that is not here, such as `shop.max_row`, is an error and not a new setting that nobody reads.

| Returns | Default, for example | |
|---|---|---|
| `bool`, `i32`, `f64` | `true`, `100`, `1.5` | Postgres has none of 64 bits |
| `std.time.Duration` | `"30s"` | kept in `ms`, up to 24.8 days. `unit: s` and `unit: min` go further |
| `pgood.Size` | `"64MB"` | kept in `kb`, up to 2 TB. Others: `byte`, `mb`, `blocks`, `wal_blocks` |
| `Option` of a number or of these two | `.None` | `off: -1` says which number that is. `off` is the same |
| `str` | `"/srv"` | a copy, since the next `SET` frees the text of the last one |
| `Option<str>` | none | `.None` until somebody sets it |
| `Vec<str>` | `["public"]` | users write `'a, "B c"'` |
| an enum of yours without fields | `.Bank` | `@pg.label` gives other words. Those in `also` are taken, but not listed |

- **Units.** Lengths are written as in `postgresql.conf`, and `kB` is not `KB` there. What cannot be kept exactly is a mistake when compiling. `fraction` keeps a double, for `"0.5ms"`.
- **Using a length.** Compare a `Duration` with another: `if waited > Settings.timeout() { .. }`. Postgres's own functions want milliseconds, and `pgood.millis(d)?` gives them as an `i32`: `WaitLatch(latch, events, pgood.millis(d)?.to_i64(), ..)`. It rounds up, so that a short wait is not none at all, and refuses what does not fit. `d.ns` has the nanoseconds. A `Size` has `.bytes`, `.kb()` and `.blocks()`.
- **Who may change it**: `userset` (everybody, if you say nothing), `suset` (superusers), `sighup` (only the configuration file), `backend` and `su_backend` (when a session starts), `postmaster` (when the server starts). With a `postmaster` setting the library must be in `shared_preload_libraries`. `pgood run` and `pgood test` do that by themselves.
- **A check** gets the new value, and refuses it with an error. It can need nothing, because Postgres also calls it where there is no transaction. It is for one value: what depends on two settings is looked at where you read them.
- **When it changes, nothing is called.** Postgres could, with an assign hook, but that must not fail and also runs while a transaction is undone. Read the setting where you need it, which costs as much as reading a variable, and compare it with the last value if something has to be made again. If that is not enough, define the setting yourself as in [`hidden`](../examples/hidden).

A session knows a setting once it has loaded the library, which the first call of a function does. Before that `SET` takes any value, and the check comes with the load. If users shall see it at once, the library has to be [loaded at start](server.md#when-the-library-loads).

**Any setting for a while**, yours or Postgres's own:

```blood
@pg.fn
pub fn careful() -> str needs { pgood.Guc, pgsys.Raw } fails { pgood.Error } {
    pgood.with_setting("work_mem", pgood.mb(64)) {
        pgood.with_settings([("statement_timeout", "5s"), ("jit", "off")]) { "sorted" }?
    }?
}
```

<!-- with:
@pg.test pub fn for_a_while() needs { pgood.testing.Server } fails { pgood.Error } {
    assert pgood.testing.Server.value("select careful()")? == "sorted"
    assert pgood.testing.Server.value("select setting = reset_val from pg_settings where name = 'work_mem'")? == "t"
}
-->

The old value is back after the block, also after an error or a trap. `pgood.set_local(name, value)?` changes it until the end of the transaction. It is the user of the query who has to have the right to change it.

## A query

Postgres runs queries for an extension through SPI. This one has two parameters, and columns with types:

```blood
/// The dearest things of a kind.
@pg.fn(returns_table: "name, price", stable)
pub fn dearest(cx: pgood.Context, kind: view str, n: i32, row: (view str, Option<f64>) -> () fails E) needs { pgapi.Transaction, pgapi.Backend, pgood.Mem, pgsys.Raw } fails { pgood.Error, E } {
    let (_, spi) = pgapi.Transaction.SPI_connect()?
    defer pgapi.Backend.SPI_finish(move spi)?
    let found = query(cx, spi, "select name, price from thing where kind = $$1 order by price desc nulls last limit $$2",
        [pgsys.TEXTOID, pgsys.INT4OID], [cx.text(kind)?.datum(), pgsys.Int32GetDatum(n)?])?
    for r in 0..found.rows {
        let name: Option<pgood.Text> = found.at(cx, r, 1)?.get()?
        let price: Option<f64> = found.at(cx, r, 2)?.get()?
        row(match name { .Some(t) => t.as_str()?, .None => "(no name)" }, price)?
    }
}

/// What a query found. It is there until `SPI_finish`: copy what you want to keep.
@derive(Copy) struct Found { table: std.ffi.MutPtr<pgsys.SPITupleTable>, rows: u64 }

/// `$1`, `$2` and so on in `sql` have these types and values. Never put a value into the text of a query.
fn query(cx: pgood.Context, spi: view pgapi.Spi, sql: str, types: Vec<i32>, values: Vec<pgsys.Datum>) -> Found needs { pgapi.Transaction, pgood.Mem, pgsys.Raw } fails { pgood.Error } {
    let oids = cx.place_all([pgsys.Oid { v: t.to_u32() } for t in types])?
    // `true` is for a query that only reads, and 0 for all rows.
    let _ = pgapi.Transaction.SPI_execute_with_args(cx.c_string(sql)?, types.len().to_i32(),
        .Some(pgapi.Oid_pointer.lent(cx, oids)), .Some(pgapi.Datum_pointer.lent(cx, cx.place_all(values)?)), .None, true, 0, spi)?
    Found { table: pgsys.Globals.SPI_tuptable().read(), rows: pgsys.Globals.SPI_processed().read() }
}
/// Column `c`, from 1, of row `r`, from 0. `get` gives its value, and is an error if the column is of another type.
fn Found.at(f: Found, cx: pgood.Context, r: u64, c: i32) -> pgood.Any from { cx } needs { pgsys.Raw } fails { pgood.Error } {
    let t = f.table.read()
    let null = std.ffi.MutPtr.from_raw<bool>(pgsys.palloc0(1)?.raw())
    let d = pgsys.SPI_getbinval(t.vals.read_at(r), t.tupdesc, c, null)?
    pgood.Any.from_datum(cx, pgsys.SPI_gettypeid(t.tupdesc, c)?, if null.read() { .None } else { .Some(d) })
}
```

<!-- with:
@pg.test pub fn a_query() needs { pgood.testing.Server } fails { pgood.Error } {
    pgood.testing.Server.run("create table thing (name text, kind text, price float8); insert into thing values ('cup', 'dish', 4), ('pan', 'dish', 9.5), (null, 'dish', null), ('hat', 'cloth', 20)")?
    assert pgood.testing.Server.rows("select * from dearest('dish', 2)")? == [["pan", "9.5"], ["cup", "4"]]
    assert pgood.testing.Server.rows("select * from dearest('dish', 5)")?[2] == ["(no name)", "NULL"]
    pgood.testing.Server.run("alter table thing alter price type int")?
    assert pgood.testing.Server.error("select * from dearest('dish', 5)")?.message == "a value has the type integer, not double precision"
}
-->

The types of the parameters have names in `pgsys`: `BOOLOID`, `INT4OID`, `INT8OID`, `FLOAT8OID`, `TEXTOID`, `TIMESTAMPTZOID`. Their values come from `pgsys.Int64GetDatum(n)?`, `pgsys.Float8GetDatum(x)?` and the like, and from `.datum()` of a type of `pgood`. `numeric` is not `float8`: ask for a `pgood.Numeric`, or write `price::float8` in the query.

For a function that writes, pass `false`, and leave out `stable`. To call one function of SQL there is a [shorter way](functions.md), `cx.function`.

## An aggregate

A struct is what Postgres keeps for a group while it reads the rows:

```blood
/// The mean of values that do not weigh the same. NULL if there are no rows.
@pg.aggregate(parallel_safe)
@derive(Copy) pub struct WeightedMean { sum: f64, weights: f64 }

/// What a row does to it. A row with a NULL is left out, unless a parameter is an Option.
pub fn WeightedMean.step(mut s: WeightedMean, value: f64, weight: f64) fails { pgood.Error } {
    if weight < 0.0 { fail pgood.Error.new(pgsys.ERRCODE_INVALID_PARAMETER_VALUE, "a weight must not be negative: $weight") }
    s.sum += value * weight
    s.weights += weight
}
/// What comes out at the end.
pub fn WeightedMean.finish(s: WeightedMean) -> Option<f64> { if s.weights == 0.0 { .None } else { .Some(s.sum / s.weights) } }
/// Joins what two workers have. Without it, one process reads all rows.
pub fn WeightedMean.combine(mut s: WeightedMean, other: WeightedMean) { s.sum += other.sum; s.weights += other.weights }
```

<!-- with:
@pg.test pub fn an_aggregate() needs { pgood.testing.Server } fails { pgood.Error } {
    assert pgood.testing.Server.rows("select weighted_mean(v, w), weighted_mean(v, w) filter (where false) from (values (1.0, 1.0), (4.0, 2.0), (9.0, null)) t(v, w)")? == [["3", "NULL"]]
}
-->

In SQL it is `weighted_mean(value, weight)`. All fields start at 0. A struct with a `Vec` or a `Map` needs a function `start` that makes the first one, and `@derive(bind.Pack)` in place of `Copy` if it has a `combine`. The example [`stats`](../examples/stats) has one of these, and an ordered-set aggregate, such as `percentile(0.5) within group (order by x)`. An aggregate has no `immutable` or `stable`, because SQL has none for it.

## An error that helps

`pgood.Error.new` takes an SQLSTATE and a message. To say more, write the fields:

```blood
/// How much `part` is of `whole`, in percent.
@pg.fn(immutable, parallel_safe)
pub fn percent(part: f64, whole: f64) -> f64 fails { pgood.Error } {
    if whole == 0.0 {
        fail pgood.Error {
            state: pgsys.ERRCODE_DIVISION_BY_ZERO
            message: "there is nothing to be a part of"
            detail: "The part is $part, and the whole is 0."
            hint: "Leave out empty groups: WHERE whole <> 0."
        }
    }
    100.0 * part / whole
}
```

```text
ERROR:  there is nothing to be a part of
DETAIL:  The part is 3.0, and the whole is 0.
HINT:  Leave out empty groups: WHERE whole <> 0.
```

A test can look at each of them:

```blood
@pg.test pub fn nothing_has_no_parts() needs { pgood.testing.Server } fails { pgood.Error } {
    let e = pgood.testing.Server.error("select percent(3, 0)")?
    assert e.sqlstate() == "22012" && e.detail == "The part is 3.0, and the whole is 0."
}
```

By custom a message is one phrase without a full stop, and detail and hint are sentences. For a condition that Postgres does not know, take an SQLSTATE of your own: `state: pgood.sqlstate("SH001")`.

## A lookup that is made once

A query calls a function for every row, often with the same few values. A `pgood.Cache` keeps what it found for the rest of the query:

```blood
@pg.sql(name: "rates", creates: [table: "rate"], """
    CREATE TABLE rate (currency text PRIMARY KEY, euros float8 NOT NULL);
    CREATE FUNCTION rate_of(text) RETURNS float8 STABLE STRICT LANGUAGE sql AS 'SELECT euros FROM rate WHERE currency = $1';
    """)

/// The currencies that this query has asked for. `.None`: there is no such currency.
pub struct Rates { known: Map<str, Option<f64>> }

/// What an amount is in euros. NULL if the currency is unknown.
@pg.fn(stable, requires: ["rates"])
pub fn in_euros(cx: pgood.Context, mut cache: pgood.Cache<Rates>, amount: f64, currency: view str) -> Option<f64> needs { pgood.Mem } fails { pgood.Error } {
    // Taken out while it changes, and put back below.
    let rates = std.mem.replace(mut cache.value, .None) ?? Rates { known: Map.new() }
    if !rates.known.contains(currency) {
        let rate: Option<f64> = cx.function("rate_of(text)")?.call((cx.text(currency)?,))?
        rates.known.insert(currency.to_owned(), rate)
    }
    let rate = rates.known.lookup(currency) ?? .None
    cache.value = .Some(move rates)
    rate.map { move r => amount * r }
}
```

<!-- with:
@pg.test pub fn a_lookup() needs { pgood.testing.Server } fails { pgood.Error } {
    pgood.testing.Server.run("insert into rate values ('USD', 0.5), ('SEK', 0.25)")?
    assert pgood.testing.Server.value("select string_agg(in_euros(n, c)::text, ' ') from (values (2, 'USD'), (4, 'SEK'), (6, 'USD'), (1, 'XXX')) t(n, c)")? == "1 1 3"
}
-->

The cache is no argument in SQL, where the function is `in_euros(amount, currency)`. The next query starts with an empty one, so it sees what has changed. What is loaded as a whole is shorter: `let m = cache.get() { load()? }?`. A `pgood.Session` keeps its value until the session ends, so use it only for what does not change, or that you can [check](../examples/hits).
