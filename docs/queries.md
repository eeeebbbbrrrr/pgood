# Queries

A function that asks queries takes a context, `cx: aorta.Context`, and says so with `needs { aorta.Spi, aorta.Mem }`. These work on a table `thing (id, name, kind, price)`:

```blood
/// The things of a kind, the dearest first.
@pg.fn(returns_table: "name, price", stable)
pub fn of_a_kind(cx: aorta.Context, kind: view str, n: i32, row: (view str, Option<f64>) -> () fails E) needs { aorta.Spi, aorta.Mem } fails { aorta.Error, E } {
    for r in cx.rows("select name, price from thing where kind = $1 order by price desc nulls last limit $2", (kind, n))? {
        let .Some(name) = r.named<aorta.Text>("name")? else { continue }
        row(name.as_str()?, r.get(2)?)?
    }
}
/// How many there are.
@pg.fn(stable)
pub fn how_many(cx: aorta.Context, kind: view str) -> Option<i64> needs { aorta.Spi, aorta.Mem } fails { aorta.Error } {
    cx.value("select count(*) from thing where kind = $1", (kind,))?
}
/// Adds one, and gives its number.
@pg.fn
pub fn add(cx: aorta.Context, name: view str, kind: view str) -> Option<i32> needs { aorta.Spi, aorta.Mem } fails { aorta.Error } {
    let _ = cx.run("delete from thing where name = $1", (name,))?
    cx.value("insert into thing (name, kind) values ($1, $2) returning id", (name, kind))?
}
```

<!-- with:
@pg.test pub fn things() needs { aorta.testing.Server } fails { aorta.Error } {
    aorta.testing.Server.run("create table thing (id int generated always as identity, name text, kind text, price float8); insert into thing (name, kind, price) values ('cup', 'dish', 4), ('pan', 'dish', 9.5), (null, 'dish', null), ('hat', 'cloth', 20)")?
    assert aorta.testing.Server.rows("select * from of_a_kind('dish', 5)")? == [["pan", "9.5"], ["cup", "4"]]
    assert aorta.testing.Server.rows("select how_many('dish'), add('cup', 'dish'), how_many('dish')")? == [["3", "5", "3"]]
    aorta.testing.Server.run("alter table thing alter price type int")?
    assert aorta.testing.Server.error("select * from of_a_kind('dish', 5)")?.message == "column 2 (\"price\") is integer, not double precision"
}
-->

| | For | Gives |
|---|---|---|
| `cx.value(sql, args)?` | one value: of a query, or of `insert .. returning id` | `Option<T>`: `.None` for NULL and for no row |
| `cx.rows(sql, args)?` | any statement that gives rows, also `insert .. returning` and `select .. for update` | `[aorta.Row]` |
| `cx.run(sql, args)?` | a statement of which you need no rows | how many rows it wrote, deleted or found |

- **Values are arguments, not text.** `$1` to `$8` are the values of the tuple: `(a, b)`, `(a,)` for one, `()` for none. Their types come from Blood, so write `7i32`, and `Option<i64>.None` for a NULL. SQL has no unsigned numbers: give an `i64`, as in `(name.len().to_i64(),)`.
- **The name of a table cannot be an argument.** Put it into the text with `cx.quote_ident(name)?`. For a statement that takes no arguments, such as `create role`, there is `cx.quote_literal(text)?`.
- **`cx.value` takes the first row** that a query finds. A statement that writes must give one row or none: more are an error, P0003.
- **Columns** are read by number, from 1, or by name: `r.get<i64>(1)?`, `r.named<i64>("id")?`. A column of another type is an error that names both. `numeric` is not `float8`: ask for an `aorta.Numeric`, or write `price::float8`. For a type of your own, ask for `x::text`.
- **Whose rights?** Those of the caller, and the caller's `search_path`. A `SECURITY DEFINER` function has its owner's rights but still the caller's `search_path`: set one for the function, or write the schema of every table, function and operator.

**Texts that are not yours alone.** A tuple takes what you put into it. A parameter of type `view str` or an `aorta.Text` goes in as it is. But a `str` in a list or in a struct is only lent to you there, so lend it on, under a name of type `view str`. That copies nothing:

```blood
struct Usual { name: str, price: f64 }
fn usual() -> Vec<Usual> { [Usual { name: "cup", price: 4.0 }, Usual { name: "pan", price: 9.5 }] }
/// Adds the usual things and some more, all of one kind.
@pg.fn
pub fn add_many(cx: aorta.Context, more: Vec<str>, kind: view str) needs { aorta.Spi, aorta.Mem } fails { aorta.Error } {
    for u in usual() {
        let name: view str = u.name
        let _ = cx.run("insert into thing (name, kind, price) values ($1, $2, $3)", (name, kind, u.price))?
    }
    for m in more {
        let name: view str = m
        let _ = cx.run("insert into thing (name, kind) values ($1, $2)", (name, kind))?
    }
}
```

<!-- with:
@pg.test pub fn many_things() needs { aorta.testing.Server } fails { aorta.Error } {
    aorta.testing.Server.run("create table thing (id int generated always as identity, name text, kind text, price float8)")?
    aorta.testing.Server.run("select add_many('{lid,jug}', 'dish')")?
    assert aorta.testing.Server.value("select string_agg(name, ' ' order by id) from thing where kind = 'dish'")? == "cup pan lid jug"
}
-->

`(u.name.clone(), kind, u.price)` works too, with a copy.

## For each row: plans that are kept

Postgres plans the text of a query in each call. For a function that is called for each row, keep the plan:

```blood
/// The name of a thing.
@pg.fn(stable)
pub fn name_of(cx: aorta.Context, id: i32) -> Option<aorta.Text> from { cx } needs { aorta.Spi, aorta.Mem } fails { aorta.Error } {
    cx.prepared("select name from thing where id = $1").value((id,))?
}
```

<!-- with:
@pg.test pub fn a_kept_plan() needs { aorta.testing.Server } fails { aorta.Error } {
    aorta.testing.Server.run("create table thing (id int, name text); insert into thing values (1, 'cup'), (2, 'pan')")?
    assert aorta.testing.Server.value("select string_agg(name_of(i), ' ') from generate_series(1, 3) i")? == "cup pan"
}
-->

- `cx.prepared(sql)` has `value`, `rows` and `run`. The first call makes the plan, and it stays until the session ends. Postgres makes it anew when a table changes.
- About 250 plans are kept, by text and types, and the one that was used longest ago makes room. So use it for a text that is always the same, not for one that you put together.

## Many rows: cursors

`cx.rows` has all rows in memory at once. A cursor has some at a time, and is faster when there are many: 100,000 small rows took 9.4 ms in place of 12.5.

```blood
/// The bytes of all names.
@pg.fn(stable)
pub fn all_bytes(cx: aorta.Context) -> i64 needs { aorta.Spi, aorta.Mem } fails { aorta.Error } {
    let sum: i64 = 0
    cx.each("select name from thing", ()) { r => if r.get<aorta.Text>(1)? is .Some(t) { sum += t.size()?.to_i64() } }?
    sum
}
/// Opens a cursor for SQL, which reads on where this stops.
@pg.fn
pub fn after_the_first(cx: aorta.Context) -> str needs { aorta.Spi, aorta.Mem } fails { aorta.Error } {
    let c = cx.cursor("select name from thing order by name", ())?
    errdefer c.close()
    let _ = c.move_by(1)?
    c.keep()
}
```

<!-- with:
@pg.test pub fn some_at_a_time() needs { aorta.testing.Server } fails { aorta.Error } {
    aorta.testing.Server.run("create table thing (id int, name text); insert into thing values (1, 'cup'), (2, 'plate')")?
    assert aorta.testing.Server.value("select all_bytes()")? == "8"
    aorta.testing.Server.run("create function pg_temp.next() returns text language plpgsql as 'declare c refcursor := after_the_first(); s text; begin fetch c into s; return s; end'")?
    assert aorta.testing.Server.value("select pg_temp.next()")? == "plate"
}
-->

- **`cx.each`** calls your block with each row. The row ends with the block, so `copy_to` what you keep.
- **`cx.cursor`** is for all else: `c.fetch(1000)?` gives the next rows, and none at the end. They are there until the next `fetch`, and the compiler refuses to read them later.
- **End it** with `defer c.close()`, which the compiler asks for. Or `c.keep()` leaves it open until the transaction ends, and gives its name, for a function that returns a `refcursor` as text.
- **Back and forth:** `cx.scroll_cursor` opens one for `fetch_back`, `move_by` with less than 0, and `move_to`.
- **One that SQL opened** is found by its name: `cx.find_cursor(name)?`.

## In a trigger

A statement trigger can name the tables of the rows that changed, with `referencing new table as ..`. Queries in the trigger function see them by these names:

```blood
/// `create trigger .. after insert on t referencing new table as added for each statement execute function count_added()`
@pg.trigger
pub fn count_added(cx: aorta.Context) needs { aorta.Spi, aorta.Mem } fails { aorta.Error } {
    let _ = cx.run("insert into counted select count(*) from added", ())?
}
```

<!-- with:
@pg.test pub fn what_was_added() needs { aorta.testing.Server } fails { aorta.Error } {
    aorta.testing.Server.run("create table counted (n int8); create table goods (id int);
        create trigger a after insert on goods referencing new table as added for each statement execute function count_added();
        insert into goods select generate_series(1, 3)")?
    assert aorta.testing.Server.value("select n from counted")? == "3"
}
-->

Cursors do not see them, and neither does a function that the trigger calls with SQL.

## A statement that you do not know

`cx.execute(sql, args)?` runs anything and tells what came of it: the `rows`, the `count`, and a `code` such as `pgsys.SPI_OK_INSERT`. `r.columns()?` has the names and types of a row, and `r.any(n)?` a value of any type. With `pgsys.Raw`, the result's `columns()?` works without rows too, and `r.tuple()?` is the row as an `aorta.Tuple`, whose `text(c)?` prints any value.

## Procedures that commit

A function runs within the statement that calls it. A procedure can end the transaction and begin the next one, so that a long work is done in parts:

```blood
/// Deletes old lines, a thousand at a time.
@pg.fn(procedure)
pub fn expire(mut p: aorta.Procedure, days: i32) needs { aorta.Commit, aorta.Spi, aorta.Mem } fails { aorta.Error } {
    loop {
        let n = p.cx().run("delete from line where id in (select id from line where age > $1 limit 1000)", (days,))?
        if n == 0 { return }
        p.commit()?
    }
}
/// Copies the names of things, and commits after each hundred.
@pg.fn(procedure)
pub fn copy_names(mut p: aorta.Procedure) needs { aorta.Commit, aorta.Spi, aorta.Mem } fails { aorta.Error } {
    let c = p.cursor("select name from thing order by name", ())?
    defer c.close()
    loop {
        let rows = c.fetch(p, 100)?
        if rows.is_empty() { return }
        for r in rows { let _ = p.cx().run("insert into copied values ($1)", (r.get<aorta.Text>(1)?,))? }
        p.commit()?
    }
}
```

<!-- with:
@pg.test(isolated) pub fn in_parts() needs { aorta.testing.Sessions } fails { aorta.Error } {
    let s = aorta.testing.session()?
    s.run("create table line as select i as id, i % 10 as age from generate_series(1, 5000) i; create table thing as select 'n' || i as name from generate_series(1, 250) i; create table copied (name text)")?
    s.run("call expire(4)")?
    assert s.value("select count(*) from line")? == "2500"
    s.run("call copy_names()")?
    assert s.value("select count(*) || ' ' || count(distinct xmin::text) from copied")? == "250 3"
    assert s.error("begin; call expire(2)")?.sqlstate() == "2D000"
}
-->

- **Only a procedure that commits takes `mut p: aorta.Procedure`.** Any other takes an `aorta.Context`, as a function does. Both are made with `@pg.fn(procedure)`, return nothing, and are called with `call expire(30)`.
- **`p.cx()`** is the context to ask queries in. What you read there ends with the transaction, and the compiler refuses to use it later. For longer, keep a number, a `Vec`, or `t.as_str()?.to_owned()`. The arguments stay.
- **`p.commit()?` and `p.rollback()?`** begin the next transaction at once. `p.commit_and_chain()?` and `p.rollback_and_chain()?` give it the same isolation level.
- **`p.cursor`** lives past a commit, and `p.cx().cursor` does not. The first commit reads all rows that are left, and Postgres keeps them, on disk if they are many.
- **`p.call(sql, args)?`** is for a `call` or `do` that may commit itself, and for what must come first in a transaction, such as `set transaction isolation level serializable`. What a procedure gives back in `inout` parameters is not read.
- **The caller decides whether a procedure may commit.** It may if `call` is a statement of its own, or in a procedure or `do` block that may. Within `begin`, from a function, in a block with `exception`, or in the block of `with_setting`, `p.commit()` is an error, 2D000.
- **A commit can fail**, as with a deferred constraint. Then all since the last commit is undone. To go on in a new transaction, catch the error and hand it to `aorta.recover`. After any other error, go on only [in a subtransaction](server.md#going-on-after-an-error), which must be over when you commit.
- **Close what you opened with `pgapi`**, such as a table, before a commit: the compiler does not see that Postgres closes it. After a commit, ask for `p.cx()` before you call `pgapi`: it takes the snapshot that many functions need.

## What a query sees

It depends on how you declare your function, as in PL/pgSQL:

- **`volatile`**, the default: each query sees what was written before it, by your function, by the command that called it, and by transactions that have committed since.
- **`stable`** and **`immutable`**: all queries see what the calling command sees. In `insert .. returning f()`, a `stable` `f` sees none of the new rows. Its queries cannot write or lock, and cost a little less.

A trigger, a procedure, a worker and a callback are like a `volatile` function. A cursor sees what was there when it was opened.

## Errors, and going on after one

An error in a query ends your function and the statement that called it. Its CONTEXT has the text of the query, also when a column is of another type than the one you asked for. To go on, wrap the query in a subtransaction, as `begin .. exception` does in PL/pgSQL: [Going on after an error](server.md#going-on-after-an-error), and the example [`attempt`](../examples/attempt). Then what the query wrote is undone. If you only catch the error, it can stay. Rows that you have read can still be used.

`commit` and `rollback` are refused as the text of a query, and so is `copy` to or from the client.

## How long a value is there

As long as `cx`: until your function returns, and for its result as long as Postgres needs that. A text is read where Postgres put it, without a copy, and can be returned. The compiler refuses to keep it any longer.

In a long loop, `value` and `run` leave nothing behind but the value. The rows of `rows` stay until `cx` ends, so ask in a context that ends each time, and copy what you keep:

<!-- in:
@pg.fn pub fn longest(cx: aorta.Context, tables: [str]) -> Option<aorta.Text> from { cx } needs { aorta.Spi, aorta.Mem } fails { aorta.Error } {
HERE
    longest
}
-->
```blood
let longest: Option<aorta.Text> = .None
let most: u64 = 0
for table in tables {
    let one = cx.child()?
    defer one.delete()
    for r in one.cx().rows("select name from ${cx.quote_ident(table)?}", ())? {
        let .Some(name) = r.get<aorta.Text>(1)? else { continue }
        if name.size()? > most { most = name.size()?; longest = .Some(name.copy_to(cx)?) }
    }
}
```

<!-- with:
@pg.test pub fn the_longest() needs { aorta.testing.Server } fails { aorta.Error } {
    aorta.testing.Server.run("create table a (name text); create table \"B c\" (name text); insert into a values ('x'), ('xyz'), (null); insert into \"B c\" values ('four')")?
    assert aorta.testing.Server.value("select longest(array['a', 'B c'])")? == "four"
}
-->
