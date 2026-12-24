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
    cx.value("insert into thing (name, kind) values ($1, $2) returning id", (name, kind))?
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
| `cx.value(sql, args)?` | one value: of a query, or of `insert .. returning id` | `Option<T>`: `.None` for NULL, and also for no row |
| `cx.rows(sql, args)?` | any statement that gives rows, also `insert .. returning` and `select .. for update` | `[pgood.Row]` |
| `cx.run(sql, args)?` | a statement of which you need no rows | how many rows it wrote, deleted or found |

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

- `cx.prepared(sql)` has `value`, `rows` and `run`, with the same meaning. The first call makes the plan, and it stays until the session ends.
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

`cx.execute(sql, args)?` runs any statement and tells what came of it: `rows`, the `count`, and the `code` that says what it was, such as `pgsys.SPI_OK_INSERT`. `columns()?` gives the names and types of the columns, also if there are no rows. `r.tuple()?` gives a row whole, as a `pgood.Tuple`, whose `text(c)?` prints a value of any type. The last two need `pgsys.Raw`.

## Procedures that commit

A function runs within the statement that calls it. A procedure can end the transaction and begin the next one, so that a long work is done in parts:

```blood
/// Deletes old lines, a thousand at a time.
@pg.fn(procedure)
pub fn expire(mut p: pgood.Procedure, days: i32) needs { pgood.Commit, pgood.Spi, pgood.Mem } fails { pgood.Error } {
    loop {
        let n = p.cx().run("delete from line where id in (select id from line where age > $1 limit 1000)", (days,))?
        if n == 0 { return }
        p.commit()?
    }
}
/// Copies the names of things, and commits after each hundred.
@pg.fn(procedure)
pub fn copy_names(mut p: pgood.Procedure) needs { pgood.Commit, pgood.Spi, pgood.Mem } fails { pgood.Error } {
    let c = p.cursor("select name from thing order by name", ())?
    defer c.close()
    loop {
        let rows = c.fetch(p, 100)?
        if rows.is_empty() { return }
        for r in rows { let _ = p.cx().run("insert into copied values ($1)", (r.get<pgood.Text>(1)?,))? }
        p.commit()?
    }
}
```

<!-- with:
@pg.test(isolated) pub fn in_parts() needs { pgood.testing.Sessions } fails { pgood.Error } {
    let s = pgood.testing.session()?
    s.run("create table line as select i as id, i % 10 as age from generate_series(1, 5000) i; create table thing as select 'n' || i as name from generate_series(1, 250) i; create table copied (name text)")?
    s.run("call expire(4)")?
    assert s.value("select count(*) from line")? == "2500"
    s.run("call copy_names()")?
    assert s.value("select count(*) || ' ' || count(distinct xmin::text) from copied")? == "250 3"
    assert s.error("begin; call expire(2)")?.sqlstate() == "2D000"
}
-->

- **`mut p: pgood.Procedure` is only for a procedure that commits**, and `pgood check` refuses it elsewhere. A procedure that does not takes a `pgood.Context`, as a function does. Both are made with `@pg.fn(procedure)`, return nothing, and are called with `call expire(30)`.
- **`p.cx()`** is the context to ask queries in. All that you read there ends with the transaction, and the compiler refuses to use it later. What you need longer, own: numbers, `t.as_str()?.to_owned()`, a `Vec`. The arguments stay.
- **`p.commit()?` and `p.rollback()?`** begin the next transaction at once. `p.commit_and_chain()?` and `p.rollback_and_chain()?` give it the same isolation level.
- **`p.cursor(sql, args)?`** lives past a commit, as `for r in select ..` does in PL/pgSQL. One from `p.cx().cursor` does not. The first commit reads all rows that are left, and Postgres keeps them, on disk if they are many.
- **`p.call(sql, args)?`** is for a `call` or `do` that may commit itself, and for what must come first in a transaction: `p.call("set transaction isolation level serializable", ())?`. What a procedure gives back in `inout` parameters is not read.
- **Where a procedure may commit** is up to its caller: when `call` is a statement of its own, or in a procedure or `do` block for which the same holds. Within `begin`, from a function, in a block with `exception`, or in the block of `with_setting`, `p.commit()` is an error (2D000).
- **A commit can fail**, as with a deferred constraint. Then all since the last commit is undone. If you catch the error and hand it to `pgood.recover`, the procedure goes on in a new transaction, and its cursors do too. Without that the error ends the procedure. After any other error of Postgres, go on only [in a subtransaction](server.md#going-on-after-an-error), which must be over when you commit.
- **What you opened with `pgapi`**, such as a table, must be closed before a commit. Postgres closes it, and the compiler does not see that. After a commit, ask for `p.cx()` before you call a function of `pgapi`: many need the snapshot that it takes.

## What a query sees

It depends on how you declare your function, as in PL/pgSQL:

- **`volatile`**, which is the default: each query sees everything that was written before it, by your function, by the command that called it, and by other transactions that have committed since. Nothing sees what it writes itself.
- **`stable`** and **`immutable`**: all queries see the same, which is what the calling command sees. In `insert .. returning f()`, a `stable` function `f` sees none of the new rows. Its queries cannot write or lock: SPI refuses with "is not allowed in a non-volatile function". They cost a little less.
- A trigger, a procedure, a worker and a callback are like a `volatile` function.

## Errors, and going on after one

- An error in a query is an error of your function, and ends the statement that called it. To go on, wrap the query in a subtransaction: [Going on after an error](server.md#going-on-after-an-error), and the example [`attempt`](../examples/attempt). What the query wrote is undone, what was before it stays. This is what `begin .. exception` does in PL/pgSQL.
- Rows that you read before or in the subtransaction can still be used after it was rolled back.
- `commit` and `rollback` are refused as text of a query: see [Procedures that commit](#procedures-that-commit). So is `copy` to or from the client.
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
