# Recipes

Six things that most extensions need, each complete enough to copy. All of them are compiled and run by the tests of Aorta.

Where `aorta` has no shorter way, they call Postgres's own functions, as C does. For everything that is named here, `aorta show NAME` says more, and the [reference](reference.md) has all of `aorta`.

Code that calls `pgapi` or `pgsys` needs `ffi: Ffi {}` in `package.blood`. `aorta new` leaves it out on purpose: without it, Blood refuses all code in your package that follows a raw pointer. Add it when you first call Postgres yourself.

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
    @pg.guc(default: "64MB", min: "1MB") fn cache_size() -> aorta.Size;
    @pg.guc(default: .Bank) fn rounding() -> Rounding;
    /// Where the lists go.
    @pg.guc(default: "/srv/lists", check: absolute, suset) fn directory() -> str;
}
pub fn absolute(new: view str) fails { aorta.Error } {
    if !new.starts_with("/") { fail aorta.Error { state: pgsys.ERRCODE_INVALID_PARAMETER_VALUE, message: "\"$new\" is not an absolute path", hint: "Begin it with a /." } }
}

@pg.fn pub fn most() -> i32 needs { Settings } { Settings.max_rows() }
```

<!-- with:
@pg.test pub fn a_setting() needs { aorta.testing.Server } fails { aorta.Error } {
    assert aorta.testing.Server.value("select most()")? == "100"
    aorta.testing.Server.run("set recipes.max_rows = 7; set recipes.patience = '2min'; set recipes.cache_size = '1.5GB'; set recipes.rounding = even")?
    assert aorta.testing.Server.value("select most()")? == "7"
    assert aorta.testing.Server.value("show recipes.rounding")? == "bank"
    assert aorta.testing.Server.error("set recipes.max_rows = 0")?.sqlstate() == "22023"
    assert aorta.testing.Server.error("set recipes.max_row = 7")?.sqlstate() == "42602"
    assert aorta.testing.Server.error("set recipes.directory = 'x'")?.hint == "Begin it with a /."
}
-->

The comment is what `pg_settings` shows. The name starts with the name of the extension, or with `@pg.settings(prefix: "..")`. A name with that prefix that is not here, such as `shop.max_row`, is an error and not a new setting that nobody reads.

| Returns | Default, for example | |
|---|---|---|
| `bool`, `i32`, `f64` | `true`, `100`, `1.5` | Postgres has none of 64 bits |
| `std.time.Duration` | `"30s"` | kept in `ms`, up to 24.8 days. `unit: s` and `unit: min` go further |
| `aorta.Size` | `"64MB"` | kept in `kb`, up to 2 TB. Others: `byte`, `mb`, `blocks`, `wal_blocks` |
| `Option` of a number or of these two | `.None` | `off: -1` says which number that is. `off` is the same |
| `str` | `"/srv"` | a copy, since the next `SET` frees the text of the last one |
| `Option<str>` | none | `.None` until somebody sets it |
| `Vec<str>` | `["public"]` | users write `'a, "B c"'` |
| an enum of yours without fields | `.Bank` | `@pg.label` gives other words. Those in `also` are taken, but not listed |

- **Units.** Lengths are written as in `postgresql.conf`, and `kB` is not `KB` there. What cannot be kept exactly is a mistake when compiling. `fraction` keeps a double, for `"0.5ms"`.
- **Using a length.** Compare a `Duration` with another: `if waited > Settings.timeout() { .. }`. Postgres's own functions want milliseconds, and `aorta.millis(d)?` gives them as an `i32`: `WaitLatch(latch, events, aorta.millis(d)?.to_i64(), ..)`. It rounds up, so that a short wait is not none at all, and refuses what does not fit. `d.ns` has the nanoseconds. A `Size` has `.bytes`, `.kb()` and `.blocks()`.
- **Who may change it**: `userset` (everybody, if you say nothing), `suset` (superusers), `sighup` (only the configuration file), `backend` and `su_backend` (when a session starts), `postmaster` (when the server starts). With a `postmaster` setting the library must be in `shared_preload_libraries`. `aorta run` and `aorta test` do that by themselves.
- **A check** gets the new value, and refuses it with an error. It can need nothing, because Postgres also calls it where there is no transaction. It is for one value: what depends on two settings is looked at where you read them.
- **When it changes, nothing is called.** Postgres could, with an assign hook, but that must not fail and also runs while a transaction is undone. Read the setting where you need it, which costs as much as reading a variable, and compare it with the last value if something has to be made again. If that is not enough, define the setting yourself as in [`hidden`](../examples/hidden).

A session knows a setting once it has loaded the library, which the first call of a function does. Before that `SET` takes any value, and the check comes with the load. If users shall see it at once, the library has to be [loaded at start](server.md#when-the-library-loads).

**Any setting for a while**, yours or Postgres's own:

```blood
@pg.fn
pub fn careful() -> str needs { aorta.Guc, pgsys.Raw } fails { aorta.Error } {
    aorta.with_setting("work_mem", aorta.mb(64)) {
        aorta.with_settings([("statement_timeout", "5s"), ("jit", "off")]) { "sorted" }?
    }?
}
```

<!-- with:
@pg.test pub fn for_a_while() needs { aorta.testing.Server } fails { aorta.Error } {
    assert aorta.testing.Server.value("select careful()")? == "sorted"
    assert aorta.testing.Server.value("select setting = reset_val from pg_settings where name = 'work_mem'")? == "t"
}
-->

The old value is back after the block, also after an error or a trap. `aorta.set_local(name, value)?` changes it until the end of the transaction. It is the user of the query who has to have the right to change it.

## A query

```blood
/// The dearest things of a kind.
@pg.fn(returns_table: "name, price", stable)
pub fn dearest(cx: aorta.Context, kind: view str, n: i32, row: (view str, Option<f64>) -> () fails E) needs { aorta.Spi, aorta.Mem } fails { aorta.Error, E } {
    for r in cx.rows("select name, price from thing where kind = $1 order by price desc nulls last limit $2", (kind, n))? {
        let name = r.get<aorta.Text>(1)?
        row(match name { .Some(t) => t.as_str()?, .None => "(no name)" }, r.named("price")?)?
    }
}
```

<!-- with:
@pg.test pub fn a_query() needs { aorta.testing.Server } fails { aorta.Error } {
    aorta.testing.Server.run("create table thing (name text, kind text, price float8); insert into thing values ('cup', 'dish', 4), ('pan', 'dish', 9.5), (null, 'dish', null), ('hat', 'cloth', 20)")?
    assert aorta.testing.Server.rows("select * from dearest('dish', 2)")? == [["pan", "9.5"], ["cup", "4"]]
    assert aorta.testing.Server.rows("select * from dearest('dish', 5)")?[2] == ["(no name)", "NULL"]
}
-->

`cx.value` gives one value, `cx.rows` gives rows, and `cx.run` runs a statement and gives the number of its rows: [Queries](queries.md). To call one function of SQL there is a [shorter way](functions.md), `cx.function`.

## A table

What a C function takes as `Relation` comes from `table_open`, which also locks the table. `t.rel()` lends it to other functions:

```blood
/// How many pages of 8 kB a table has.
@pg.fn
pub fn pages(table: pgsys.Oid) -> i64 needs { pgapi.Transaction } fails { aorta.Error } {
    let t = pgapi.table_open(table, pgapi.AccessShareLock {})?
    defer pgapi.table_close(move t, pgapi.AccessShareLock {})
    pgapi.Transaction.RelationGetNumberOfBlocks(t.rel())?.to_i64()
}
```

<!-- with:
@pg.test pub fn a_table() needs { aorta.testing.Server } fails { aorta.Error } {
    assert aorta.testing.Server.value("select pages('pg_class'::regclass) = pg_relation_size('pg_class') / 8192")? == "t"
}
-->

`table_open` does not ask whether the user may read the table. A query does.

## An aggregate

A struct is what Postgres keeps for a group while it reads the rows:

```blood
/// The mean of values that do not weigh the same. NULL if there are no rows.
@pg.aggregate(parallel_safe)
@derive(Copy) pub struct WeightedMean { sum: f64, weights: f64 }

/// What a row does to it. A row with a NULL is left out, unless a parameter is an Option.
pub fn WeightedMean.step(mut s: WeightedMean, value: f64, weight: f64) fails { aorta.Error } {
    if weight < 0.0 { fail aorta.Error.new(pgsys.ERRCODE_INVALID_PARAMETER_VALUE, "a weight must not be negative: $weight") }
    s.sum += value * weight
    s.weights += weight
}
/// What comes out at the end.
pub fn WeightedMean.finish(s: WeightedMean) -> Option<f64> { if s.weights == 0.0 { .None } else { .Some(s.sum / s.weights) } }
/// Joins what two workers have. Without it, one process reads all rows.
pub fn WeightedMean.combine(mut s: WeightedMean, other: WeightedMean) { s.sum += other.sum; s.weights += other.weights }
```

<!-- with:
@pg.test pub fn an_aggregate() needs { aorta.testing.Server } fails { aorta.Error } {
    assert aorta.testing.Server.rows("select weighted_mean(v, w), weighted_mean(v, w) filter (where false) from (values (1.0, 1.0), (4.0, 2.0), (9.0, null)) t(v, w)")? == [["3", "NULL"]]
}
-->

In SQL it is `weighted_mean(value, weight)`. All fields start at 0. A struct with a `Vec` or a `Map` needs a function `start` that makes the first one, and `@derive(bind.Pack)` in place of `Copy` if it has a `combine`. The example [`stats`](../examples/stats) has one of these, and an ordered-set aggregate, such as `percentile(0.5) within group (order by x)`. An aggregate has no `immutable` or `stable`, because SQL has none for it.

## An error that helps

`aorta.Error.new` takes an SQLSTATE and a message. To say more, write the fields:

```blood
/// How much `part` is of `whole`, in percent.
@pg.fn(immutable, parallel_safe)
pub fn percent(part: f64, whole: f64) -> f64 fails { aorta.Error } {
    if whole == 0.0 {
        fail aorta.Error {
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
@pg.test pub fn nothing_has_no_parts() needs { aorta.testing.Server } fails { aorta.Error } {
    let e = aorta.testing.Server.error("select percent(3, 0)")?
    assert e.sqlstate() == "22012" && e.detail == "The part is 3.0, and the whole is 0."
}
```

By custom a message is one phrase without a full stop, and detail and hint are sentences. For a condition that Postgres does not know, take an SQLSTATE of your own: `state: aorta.sqlstate("SH001")`.

**Do not leave a mistake of the user to a trap.** Blood traps when the program itself is wrong: an index past the end, a number that overflows, a failed `assert`. Postgres then reports an `ERROR` that begins with `Blood trap:`, with the file and line, and the transaction ends as after any error. But a trap skips `defer`, and what your code held in Blood's own memory at that moment stays allocated until the session ends. `fail` cleans up. So test what comes from outside, as above, and treat each trap in the server's log as a bug to fix.

## A lookup that is made once

A query calls a function for every row, often with the same few values. An `aorta.Cache` keeps what it found for the rest of the query:

```blood
@pg.sql(name: "rates", creates: [table: "rate"], """
    CREATE TABLE rate (currency text PRIMARY KEY, euros float8 NOT NULL);
    CREATE FUNCTION rate_of(text) RETURNS float8 STABLE STRICT LANGUAGE sql AS 'SELECT euros FROM rate WHERE currency = $1';
    """)

/// The currencies that this query has asked for. `.None`: there is no such currency.
pub struct Rates { known: Map<str, Option<f64>> }

/// What an amount is in euros. NULL if the currency is unknown.
@pg.fn(stable, requires: ["rates"])
pub fn in_euros(cx: aorta.Context, mut cache: aorta.Cache<Rates>, amount: f64, currency: view str) -> Option<f64> needs { aorta.Mem } fails { aorta.Error } {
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
@pg.test pub fn a_lookup() needs { aorta.testing.Server } fails { aorta.Error } {
    aorta.testing.Server.run("insert into rate values ('USD', 0.5), ('SEK', 0.25)")?
    assert aorta.testing.Server.value("select string_agg(in_euros(n, c)::text, ' ') from (values (2, 'USD'), (4, 'SEK'), (6, 'USD'), (1, 'XXX')) t(n, c)")? == "1 1 3"
}
-->

The cache is no argument in SQL, where the function is `in_euros(amount, currency)`. The next query starts with an empty one, so it sees what has changed. What is loaded as a whole is shorter: `let m = cache.get() { load()? }?`. An `aorta.Session` keeps its value until the session ends, so use it only for what does not change, or that you can [check](../examples/hits).
