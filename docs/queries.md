# Queries

A function gets a memory context, `cx: pgood.Context`, and asks it:

```blood
/// The of_a_kind things of a kind.
@pg.fn(returns_table: "name, price", stable)
pub fn of_a_kind(cx: pgood.Context, kind: view str, n: i32, row: (view str, Option<f64>) -> () fails E) needs { pgood.Spi, pgood.Mem } fails { pgood.Error, E } {
    for r in cx.rows("select name, price from thing where kind = $1 order by price desc nulls last limit $2", (kind, n))? {
        let .Some(name) = r.named<pgood.Text>("name")? else { continue }
        row(name.as_str()?, r.get(2)?)?
    }
}
/// How many there are.
@pg.fn(stable)
pub fn how_many(cx: pgood.Context, kind: view str) -> Option<i64> needs { pgood.Spi, pgood.Mem } fails { pgood.Error } {
    cx.value("select count(*) from thing where kind = $1", (kind,))?
}
/// Adds one, and gives its number.
@pg.fn
pub fn add(cx: pgood.Context, name: view str, kind: view str) -> Option<i32> needs { pgood.Spi, pgood.Mem } fails { pgood.Error } {
    let _ = cx.run("delete from thing where name = $1", (name,))?
    cx.run_rows("insert into thing (name, kind) values ($1, $2) returning id", (name, kind))?[0].get(1)?
}
```

<!-- with:
@pg.test pub fn things() needs { pgood.testing.Server } fails { pgood.Error } {
    pgood.testing.Server.run("create table thing (id int generated always as identity, name text, kind text, price float8); insert into thing (name, kind, price) values ('cup', 'dish', 4), ('pan', 'dish', 9.5), (null, 'dish', null), ('hat', 'cloth', 20)")?
    assert pgood.testing.Server.rows("select * from of_a_kind('dish', 5)")? == [["pan", "9.5"], ["cup", "4"]]
    assert pgood.testing.Server.rows("select how_many('dish'), add('cup', 'dish'), how_many('dish')")? == [["3", "5", "3"]]
    pgood.testing.Server.run("alter table thing alter price type int")?
    assert pgood.testing.Server.error("select * from of_a_kind('dish', 5)")?.message == "column 2 (\"price\") is integer, not double precision"
}
-->

| | For | Gives |
|---|---|---|
| `cx.value(sql, args)?` | one value of a query that reads | `Option<T>`: `.None` for NULL, and also for no row |
| `cx.rows(sql, args)?` | a query that reads | `[pgood.Row]` |
| `cx.run(sql, args)?` | a statement that may write | how many rows it wrote, deleted or found |
| `cx.run_rows(sql, args)?` | one that may write or lock, and gives rows: `insert .. returning`, `select .. for update` | `[pgood.Row]` |

- **Values are arguments, not text.** `$1` to `$8` are the values of the tuple: `(a, b)`, `(a,)` for one, `()` for none. Their types come from Blood, so a number needs one: `7i32`. NULL is a `.None` that says of what: `Option<i64>.None`.
- **The name of a table cannot be an argument.** Put it into the text with `cx.quote_ident(name)?`. For a statement that takes no arguments, such as `create role`, there is `cx.quote_literal(text)?`.
- **`cx.value` takes the first row** of a query that finds several. A statement that writes, such as `insert .. returning id`, must give one row or none. More are an error (P0003), because stopping at the first would leave the rest unwritten. If you catch it, see [Going on after an error](server.md#going-on-after-an-error): without a subtransaction, what was written stays.
- **Columns** are read with `r.get<i64>(1)?`, from 1, or `r.named<i64>("price")?`. If the column has another type, that is an error which names both. `numeric` is not `float8`: ask for a `pgood.Numeric`, or write `price::float8`. For a type that you made, ask for `x::text`.
- **A query that is only known when it runs:** `r.columns()?` has the names and types, and `r.any(n)?` a value of any type.
- **What comes out can be out of reach.** A query runs with the rights and the `search_path` of whoever calls your function. For a `SECURITY DEFINER` function that is your extension's owner, but still the caller's `search_path`: set one for the function, or write the schema of every table, function and operator.

Postgres runs all this through SPI, its interface for queries. PGOOD opens and closes it for you, within each call.

## For each row: plans that are kept

Postgres parses and plans the text of a query in each call. For a function that is called for each row, keep the plan:

```blood
/// The name of a thing.
@pg.fn(stable)
pub fn name_of(cx: pgood.Context, id: i32) -> Option<pgood.Text> from { cx } needs { pgood.Spi, pgood.Mem } fails { pgood.Error } {
    cx.prepared("select name from thing where id = $1").value((id,))?
}
```

<!-- with:
@pg.test pub fn a_kept_plan() needs { pgood.testing.Server } fails { pgood.Error } {
    pgood.testing.Server.run("create table thing (id int, name text); insert into thing values (1, 'cup'), (2, 'pan')")?
    assert pgood.testing.Server.value("select string_agg(name_of(i), ' ') from generate_series(1, 3) i")? == "cup pan"
}
-->

- `cx.prepared(sql)` has `value`, `rows`, `run` and `run_rows`, with the same meaning. The first call makes the plan, and it stays until the session ends.
- A plan is found by its text and the types of the values. Postgres makes it anew when a table, a type or the `search_path` changes.
- About 250 plans are kept. After that, the one that was used longest ago makes room. So use it for a text that is the same each time, and not for one that is put together from values.

## Many rows: cursors

`cx.rows` has all rows in memory at once. A cursor has some at a time and uses the same memory again, which is also faster when there are many: 100,000 small rows took 9.4 ms in place of 12.5.

```blood
/// The bytes of all names.
@pg.fn(stable)
pub fn all_bytes(cx: pgood.Context) -> i64 needs { pgood.Spi, pgood.Mem } fails { pgood.Error } {
    let sum: i64 = 0
    cx.each("select name from thing", ()) { r => if r.get<pgood.Text>(1)? is .Some(t) { sum += t.size()?.to_i64() } }?
    sum
}
/// Opens a cursor for SQL, which reads on where this stops.
@pg.fn
pub fn after_the_first(cx: pgood.Context) -> str needs { pgood.Spi, pgood.Mem } fails { pgood.Error } {
    let c = cx.cursor("select name from thing order by name", ())?
    errdefer c.close()
    let _ = c.move_by(1)?
    c.keep()
}
```

<!-- with:
@pg.test pub fn some_at_a_time() needs { pgood.testing.Server } fails { pgood.Error } {
    pgood.testing.Server.run("create table thing (id int, name text); insert into thing values (1, 'cup'), (2, 'plate')")?
    assert pgood.testing.Server.value("select all_bytes()")? == "8"
    pgood.testing.Server.run("create function pg_temp.next() returns text language plpgsql as 'declare c refcursor := after_the_first(); s text; begin fetch c into s; return s; end'")?
    assert pgood.testing.Server.value("select pg_temp.next()")? == "plate"
}
-->

- **`cx.each`** calls your block with each row. The row ends with the block, so `copy_to` what you keep.
- **`cx.cursor(sql, args)?`** gives a cursor to work with: `c.fetch(1000)?` gives the next rows, and none at the end. They are there until the next call for the cursor, and the compiler refuses to read older ones.
- **End it** with `defer c.close()`. The compiler asks for it. `c.keep()` leaves it open and gives its name, for a function that returns a `refcursor` as text. Whoever gets the name closes it, or the end of the transaction does.
- **Back and forth:** `cx.scroll_cursor` opens one for `fetch_back`, `move_by` with less than 0, and `move_to`.
- **One that SQL opened** is found by its name: `cx.find_cursor(name)?`.
- A cursor sees what was there when it was opened, whatever you write meanwhile.

## In a trigger

A statement trigger can name the tables of the rows that changed, with `referencing new table as ..`. A query in the trigger function sees them by these names, as in PL/pgSQL:

```blood
/// `create trigger .. after insert on t referencing new table as added for each statement execute function count_added()`
@pg.trigger
pub fn count_added(cx: pgood.Context) needs { pgood.Spi, pgood.Mem } fails { pgood.Error } {
    let _ = cx.run("insert into counted select count(*) from added", ())?
}
```

<!-- with:
@pg.test pub fn what_was_added() needs { pgood.testing.Server } fails { pgood.Error } {
    pgood.testing.Server.run("create table counted (n int8); create table goods (id int);
        create trigger a after insert on goods referencing new table as added for each statement execute function count_added();
        insert into goods select generate_series(1, 3)")?
    assert pgood.testing.Server.value("select n from counted")? == "3"
}
-->

A function that the trigger calls with SQL does not see them. Neither does a cursor: Postgres closes one over such a table before you could read from it, so take `cx.rows`.

## A statement that you do not know

`cx.execute(sql, args)?` runs any statement and tells what came of it: `rows`, the `count`, and the `code` that says what it was, such as `pgsys.SPI_OK_INSERT`. `columns()?` gives the names and types of the columns, also if there are no rows. `r.tuple()?` gives a row whole, as a `pgood.Tuple`, whose `text(c)?` prints a value of any type. The last two need `pgsys.Raw`. `explain` goes this way too, one row for each line.

## What a query sees

- `rows` and `value` see what the transaction has written, also what your function wrote a line before.
- They cannot write. SPI refuses it with "is not allowed in a non-volatile function" as long as the transaction has not written. Afterwards it does not look. So a write in `rows` can work in one test and fail in another: use `run_rows`.
- `run` and `run_rows` see everything written before them, and nothing that they write themselves, as any statement.
- **`stable` does not change that**, and here PL/pgSQL differs. If `insert .. returning f()` calls a `stable` function of yours for each row, its queries see the rows inserted so far, once the transaction has written. A `stable` function in PL/pgSQL sees none of them.

## Errors, and going on after one

- An error in a query is an error of your function, and ends the statement that called it. To go on, wrap the query in a subtransaction: [Going on after an error](server.md#going-on-after-an-error), and the example [`attempt`](../examples/attempt). What the query wrote is undone, what was before it stays. This is what `begin .. exception` does in PL/pgSQL.
- Rows that you read before or in the subtransaction can still be used after it was rolled back.
- `commit`, `rollback`, and `copy` to or from the client are refused, as in every function.
- A long query can be cancelled, and that ends your function whatever it does with the error.

## How long a value is there

- **As long as `cx`**: until your function returns, and for its result as long as Postgres needs that. A text is read where Postgres put it, without a copy, and it can be returned. The compiler refuses to keep a row or a text any longer.
- **Nothing gets lost in between.** SPI has memory of its own, which it frees at its end. In C, a value that was unpacked while SPI was open goes with it. Here nothing of yours runs while it is open.
- **In a long loop**, `value` and `run` leave nothing behind but the value. The rows of `rows` stay until `cx` ends, so ask in a context that ends each time, and copy what you keep:

<!-- in:
@pg.fn pub fn longest(cx: pgood.Context, tables: [str]) -> Option<pgood.Text> from { cx } needs { pgood.Spi, pgood.Mem } fails { pgood.Error } {
HERE
    longest
}
-->
```blood
let longest: Option<pgood.Text> = .None
let most: u64 = 0
for table in tables {
    let one = cx.child()?
    defer one.delete()
    for r in one.cx().rows("select name from ${cx.quote_ident(table)?}", ())? {
        let .Some(name) = r.get<pgood.Text>(1)? else { continue }
        if name.size()? > most { most = name.size()?; longest = .Some(name.copy_to(cx)?) }
    }
}
```

<!-- with:
@pg.test pub fn the_longest() needs { pgood.testing.Server } fails { pgood.Error } {
    pgood.testing.Server.run("create table a (name text); create table \"B c\" (name text); insert into a values ('x'), ('xyz'), (null); insert into \"B c\" values ('four')")?
    assert pgood.testing.Server.value("select longest(array['a', 'B c'])")? == "four"
}
-->
