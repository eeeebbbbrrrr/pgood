# Working with the server

What an extension needs besides functions and hooks: SQL of its own, code that runs when the library loads, values that stay, and errors that it goes on after.

## SQL of your own

Whatever has no annotation is SQL that you write, at the top level of a source:

```blood
@pg.sql(name: "tables", creates: [table: "rules"], """
    CREATE TABLE rules (name text PRIMARY KEY);
    SELECT pg_catalog.pg_extension_config_dump('rules', '');
    """)

@pg.sql(name: "rights", requires: ["tables", "check_rules"], """
    REVOKE EXECUTE ON FUNCTION check_rules() FROM PUBLIC;
    """)
```

<!-- with:
@pg.fn pub fn check_rules() { }
-->

- **`requires`** says what must be there before: functions and types of yours by their names in Blood, other blocks by their `name`. `pgood` puts the script in order.
- **`creates`** says what the block makes, so that what uses it comes later: `[table: "rules"]`, `[function: check_rules]`, or `[type: Point, name: "point3"]`, with the names in Blood for the last two.
- `position: "first"` or `"last"` puts one block before or after everything else.
- `@pg.sql_file("sql/tables.sql", name: "tables")` takes it from a file.
- `pgood expand` shows the script. A mistake in your SQL is told with its line in your source.

**`@pg.fn(sql: false)`** makes the C function and no SQL. Use it if you write the `CREATE FUNCTION` yourself, or if Postgres finds the function by its name, as with a background worker. The C function is called `entry_pgood_fn_NAME`. `sql: "CREATE FUNCTION .."` replaces the statement.

## When the library loads

```blood
@pg.init
pub fn start() needs { pgsys.Raw } fails { pgood.Error } {
    if !pgsys.Globals.process_shared_preload_libraries_in_progress().read() { return }
    ..
}
```

This is `_PG_init` in C: the place for registering a background worker, for example. Each session runs it when it first loads the library, and the postmaster does if the library is in `shared_preload_libraries`. There is one in an extension. If it fails, the load fails, and the next use of the library runs it again from its start. [Settings](recipes.md#a-setting) and hooks need none: `pgood` defines the settings before this runs, and installs the hooks after it. [`expire`](../examples/expire) has settings and a worker, and a crash here is told by `pgood test` with the signal.

## Calling a function of SQL

```blood
@pg.fn
pub fn priced(cx: pgood.Context, amount: f64, currency: view str) -> Option<f64> needs { pgood.Mem } fails { pgood.Error } {
    let rate = cx.function("shop.rate(text)")?
    let r: Option<f64> = rate.call((currency,))?
    r.map { move r => r * amount }
}
```

- **The name** is written as in `'shop.rate(text)'::regprocedure`, with the types of the arguments.
- **The arguments** are a tuple of up to eight: `(a, b)`, `(a,)` for one, `()` for none. A number in it needs its type: `7i32`. NULL is a `.None`.
- **The result** is an `Option`, because any function can return NULL. Its type says what you expect. If it, or an argument, is not of the type that the function has, that is an error which names both.
- **Arrays** go in and out as `pgood.Array<T>`. One that you make is `a.finish()` of `cx.new_array`.
- A `STRICT` function is not called for a NULL, as in SQL.
- `f.collated(oid)` calls it with another collation than the database's. That of the call you are in is `c.oid`, with a [`c: pgood.Collation`](functions.md#text-and-other-long-values).
- Whether the user may call the function is not asked. Ask with `pgapi.Backend.object_aclcheck`, which is `pg_proc_aclcheck` on 15, if the name comes from the user.
- Functions that return sets, aggregates, procedures, and arguments or results of types that you made need a query: `pgapi.Transaction.SPI_execute`.

**In a loop, and for each row.** `cx.function` looks into the catalogs, which takes about ten times as long as a short call. In a loop, call it once before the loop. A function of yours that a query calls for each row keeps what it found in a `pgood.Cache`:

```blood
/// The words in capitals, by the rules of the database.
@pg.fn(stable, parallel_safe)
pub fn loud(cx: pgood.Context, mut found: pgood.Cache<pgood.Functions>, s: pgood.Text) -> Option<pgood.Text> from { cx } needs { pgood.Mem } fails { pgood.Error } {
    let upper = found.function(cx, "pg_catalog.upper(text)")?
    upper.call((s,))?
}
```

One `found` is enough for any number of functions. It lasts as long as the query, for each place in it that calls yours, so a function that is replaced meanwhile is found by the next query. With two such functions, 200,000 rows took 0.2 s in place of 3.3 s.

## Which rules to trust

For each function of `pgapi`, `pgood show NAME` and your editor say where its rules come from:

- **"Read from the C code"**: someone went through the function in Postgres's sources. These are more than a thousand, among them nearly all that Postgres's own extensions and procedural languages call.
- **"Inferred"**: `pgood` worked them out from the sources and from the callers, and nobody has reviewed them. That is most functions. In a sample that was read afterwards, between one in seven and one in five allowed something that C does not.

So code that compiles can still use such a function wrongly. Before you rely on one, read the comment above it in Postgres's sources, as you would in C.

## The address of a C function

Some functions of Postgres want a pointer to a function. For a callback of your own, `pgapi` has a layer ([Hooks and callbacks](callbacks.md)). For a function that exists in C already, declare a service with its name:

```blood
@pg.callback_addresses
pub extern service Handlers {
    @c_symbol("SignalHandlerForConfigReload") fn reload() -> std.ffi.MutPtr<()>;
}
```

A function that `needs { Handlers }` gets the address with `Handlers.reload().raw()`. Never call it. The name must also be in `package.blood`, and `pgood check` says so: `ffi: Ffi { symbols: ["SignalHandlerForConfigReload"] }`.

## The fields of a struct in memory of Postgres

An entry of a shared hash table is at an address, and other sessions may change it. Then you want a pointer to one field, not a copy of the struct. In a package with `ffi: Ffi {}`, each field of a `pub` struct with `@repr(C)` has a function for that, as in the structs of `pgsys`:

```blood
@derive(Copy) @repr(C) pub struct Counter { pub name: [u8; 64], pub count: u64 }
```

<!-- in:
fn count_up(c: std.ffi.MutPtr<Counter>) -> u64 needs { pgsys.Raw } fails { pgood.Error } {
HERE
}
-->
<!-- more -->
```blood
pgsys.pg_atomic_add_fetch_u64(std.ffi.MutPtr.from_raw(Counter.count(c).raw()), 1)?      // c: std.ffi.MutPtr<Counter>
```

[`hits`](../examples/hits) counts in this way.

Do not lend such memory as a `view` or a slice of your own type. A release build relies on it that what is lent does not change, so it can drop a write or use an old value. Go through the pointer, or put a `std.cell.Cell` in the struct, as the handles of `pgapi` have. The state that a tree walker gets back from C is `mut` for the same reason: `pgapi.pointer_to(mut state)`.

## Functions that call themselves

Blood does not notice when the stack is full, and the session would crash. Begin each level with `pgsys.check_stack_depth()?`, as C functions do: it is an error (`54001`) before that happens.

## Values that stay

A Blood value ends with the call. To keep one, take a parameter of one of these types. It is no argument in SQL, and the type that it keeps must be `pub`:

```blood
pub struct Model { words: Vec<str> }

@pg.fn pub fn known(mut model: pgood.Session<Model>, word: str) -> bool fails { pgood.Error } {
    let m = model.get() { load()? }?
    m.words.contains(word)
}
```

<!-- with:
fn load() -> Model fails { pgood.Error } { Model { words: ["a"] } }
-->

| | Lasts | Shared by |
|---|---|---|
| `pgood.Cache<T>` | as long as the query runs | the calls from one place in the query |
| `pgood.Session<T>` | until the session ends | every function that names the same `T` |

- It owns what it keeps: a `Vec<str>`, not a `view str` or a `[str]` of an argument, which Postgres frees after the call. `pgood check` tells which field it is.
- `get` makes the value if there is none. `model.value` is the `Option` itself: set it to `.None` to forget.
- It is a normal value of Blood, with its own memory, and is dropped at the end.
- A rollback does not undo it. After a trap it is gone, and the next `get` makes it again.
- It is for one process. For memory that all sessions share, see the example for it in [the list](../examples/README.md).

## Going on after an error

`catch` gives you the error, but Postgres still counts it as raised: when your function returns, the statement ends with it. That is on purpose, because an error of Postgres can leave a transaction half done. To go on, do two things: undo what the failed call did, with a subtransaction, and say that you have dealt with the error:

<!-- in:
fn risky() fails { pgood.Error } { }
@pg.fn pub fn careful(cx: pgood.Context) needs { pgapi.Transaction, pgsys.Raw } fails { pgood.Error } {
HERE
}
-->
```blood
let owner = pgsys.Globals.CurrentResourceOwner().read()
let part = pgapi.Transaction.BeginInternalSubTransaction(.None)?
let failed: Option<pgood.Error> = try { risky()?; .None } catch { e => .Some(e) }
match failed {
    // Without the memory to end it well, it is still open, and nobody else would roll it back.
    .None => try { pgapi.Transaction.ReleaseCurrentSubTransaction(move part)? } catch { e => { pgsys.RollbackAndReleaseCurrentSubTransaction()?; fail e } }
    .Some(e) => {
        pgapi.Transaction.RollbackAndReleaseCurrentSubTransaction(move part)?
        pgood.recover(e)?
    }
}
pgsys.Globals.CurrentMemoryContext().write(cx.raw())     // Postgres leaves its own behind
pgsys.Globals.CurrentResourceOwner().write(owner)
```

- **The two ends need `pgsys.Raw`.** They also end what was opened inside and is still open, such as a table, while your handle still counts it as open. Close all of it inside, and there is nothing more to know.
- **`pgood.recover(e)?`** drops the error, but not a cancel: Ctrl-C and `statement_timeout` come back as the failure of `recover`, so a loop over bad rows still ends.
- **`pgood.discard(e)`** drops any error. It is for the top of a worker's loop, after `AbortCurrentTransaction`.
- An error that you made yourself with `pgood.Error.new` needs neither: it is only raised if you `fail` with it.
- `cx` is the function's parameter `cx: pgood.Context`. Without the last two lines the query that called you fails later. [`attempt`](../examples/attempt) has all of this in one function, to copy.
- `e.during("while reading row $n")` adds a line of context to an error that goes on.
