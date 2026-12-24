# Recipes

Five things that most extensions need, each complete enough to copy. All of them are compiled and run by the tests of PGOOD.

They call Postgres's own functions, as C does. The next version will have shorter ways for settings and queries; what is here will go on working. For everything that is named here, `pgood show NAME` says more, and the [reference](reference.md) has all of `pgood`.

Code that calls `pgapi` or `pgsys` needs `ffi: Ffi {}` in `package.blood`. `pgood new` leaves it out on purpose: without it, Blood refuses all code in your package that follows a raw pointer. Add it when you first call Postgres yourself.

## A setting

`SET shop.max_rows = 10`, or a line in `postgresql.conf`:

```blood
@pg.init
pub fn settings() needs { pgsys.Raw } fails { pgood.Error } {
    // Postgres keeps the address of the value, so it is in memory that stays: 4 bytes for a C int.
    let value = pgsys.MemoryContextAllocZero(pgsys.Globals.TopMemoryContext().read(), 4)?
    pgsys.DefineCustomIntVariable(
        c(c"shop.max_rows"), c(c"How many rows a list may have."), std.ffi.MutPtr.null(), std.ffi.MutPtr.from_raw(value.raw()),
        100, 1, 1000000,                // the default, the least and the most
        pgsys.PGC_USERSET, 0,           // who may change it, and its unit: pgsys.GUC_UNIT_MS lets users write '2s'
        std.ffi.CFn.null(), std.ffi.CFn.null(), std.ffi.CFn.null())?
    // From now on `SET shop.max_row = 10` is an error, and not a new setting that nobody reads.
    pgsys.MarkGUCPrefixReserved(c(c"shop"))?
}
/// The value now, as text without a unit: "on" or "off" for a bool.
fn setting(name: std.ffi.CStr) -> str needs { pgsys.Raw } fails { pgood.Error } { pgood.c_text(pgsys.GetConfigOption(c(name), false, false)?.raw()) }
fn max_rows() -> i64 needs { pgsys.Raw } fails { pgood.Error } { std.num.parse_i64(setting(c"shop.max_rows")?) ?? 100 }
/// A text in the library itself, for a parameter that Postgres keeps.
fn c(s: std.ffi.CStr) -> std.ffi.MutPtr<u8> needs { std.Unsafe } { std.ffi.MutPtr.from_raw(s.as_ptr()) }
```

<!-- with:
@pg.fn pub fn most() -> i64 needs { pgsys.Raw } fails { pgood.Error } { max_rows()? }
@pg.test pub fn a_setting() needs { pgood.testing.Server } fails { pgood.Error } {
    assert pgood.testing.Server.value("select most()")? == "100"
    pgood.testing.Server.run("set shop.max_rows = 7")?
    assert pgood.testing.Server.value("select most()")? == "7"
    assert pgood.testing.Server.error("set shop.max_rows = 0")?.sqlstate() == "22023"
    assert pgood.testing.Server.error("set shop.max_row = 7")?.sqlstate() == "42602"
}
-->

`DefineCustomBoolVariable`, `DefineCustomRealVariable`, `DefineCustomStringVariable` and `DefineCustomEnumVariable` do the same for other types. The value takes 1 byte for a bool, and 8 for a number with a fraction or a text.

A session knows the setting once it has loaded the library, which the first call of a function does. If users shall be able to `SET` it before that, the library has to be [loaded at start](server.md#when-the-library-loads).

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
