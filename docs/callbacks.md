# Hooks and callbacks

Postgres calls your extension at many places: before it plans a query, for each row of an index build, when an index of your own is searched. In Aorta all of them work the same way: **`pgapi` has a service for the callback, and you write a layer for it.** `aorta` finds the layer in your source, writes the C function that Postgres calls, and installs it when the library loads. There is nothing to register.

**The library has to be loaded.** Calling one of its functions does that, for the session. If hooks have to work in every session, name the library in `session_preload_libraries` or `shared_preload_libraries`: under `[run]` in `aorta.toml` for the development server ([`careful`](../examples/careful/aorta.toml)), and in `postgresql.conf` elsewhere.

[`examples/careful`](../examples/careful) is a complete extension with one hook and its tests. Copy it to start.

## A hook

```blood
pub layer Careful: pgapi.planner_hook needs { pgapi.Chain, pgapi.Fields, pgsys.Raw } {
    fn call(move h: pgapi.planner, cx: pgapi.MemoryContext) -> view pgapi.PlannedStmt fails { aorta.Error } {
        let q = h.parse.get()
        if q.commandType == pgsys.CMD_DELETE && q.jointree.read().quals.is_null() {
            fail aorta.Error.new(pgsys.ERRCODE_CARDINALITY_VIOLATION, "add a WHERE clause")
        }
        h.prev(cx)?
    }
}
```

- **Hooks are a chain.** Postgres calls the hook that was installed last, and each calls the one that was there before it. In C you keep that one in a variable such as `prev_planner`. Here `h` has it.
- **`h` has the parameters** under their C names, and the previous hook: that of another extension, or Postgres's own function.
- **`h.prev()?` calls the previous hook**, with the parameters as they are now. To change one, assign it first: `h.cursorOptions = 0`. It uses `h` up, so calling it twice does not compile. To use a parameter afterwards, take it out before: `let q = h.queryDesc`.
- **You cannot forget it.** A hook without a result returns `pgapi.Chained`, which only `h.prev()` and `h.skip()` give. `skip` says that nothing else shall run. A hook with a result returns that, usually what `prev` gave.
- **Often there is no previous hook.** For some hooks Postgres then has a function of its own, such as `standard_planner`, and `prev` calls that. For the others the type of `h.prev()` tells you what to do:

  | `h.prev()?` gives | If there is no previous hook |
  |---|---|
  | the hook's own type | There is a function of Postgres, and it ran. Some hooks start with one, such as `ldap_password_hook`. |
  | `pgapi.Chained` | The function of Postgres ran. If it has none, nothing happens, which is what Postgres does without a hook. |
  | `Option<T>` | `.None`: say what the answer is. `h.prev()? ?? true` for `ExecutorCheckPerms_hook`, `h.prev()? ?? false` for `get_relation_stats_hook`. `aorta` does not guess, because it is not always false or 0. |
  | `Option<pgapi.Chained>` | `.None`: Postgres would do work of its own, which a hook replaces. Do that work, and return `pgapi.Chained.by_hand()`. So far only `ExplainOneQuery_hook` in 15 and 16. |

  The comment above `prev` in the generated `pgapi.blood` says which it is.
- **An error of the previous hook goes on to Postgres**, also in a hook that may raise none of its own.
- **An error needs no care.** Use `fail` or `?` anywhere. The statement ends with your error, and the rest does not run.
- **To point at a place in the statement**, for a callback that has the `ParseState`: `fail aorta.Error.new(state, "..").located(p, pgsys.exprLocation(e)?)?`.
- `cx` is the memory that is current at the call. It is there when the result lives in memory.

A hook without a result, which does something afterwards:

```blood
pub layer OnStart: pgapi.ExecutorStart_hook needs { pgapi.Chain } {
    fn call(move h: pgapi.ExecutorStart) -> pgapi.Chained fails { aorta.Error } {
        let done = h.prev()?
        look_around()?
        done
    }
}
```

<!-- with:
fn look_around() fails { aorta.Error } { }
-->

**Majors.** A parameter that only some majors have does not matter until you name it, so one layer usually does for all. If a hook itself exists only in some, put `@pg.only(min: 18)` above the layer.

## Reading what you are given

`x.get()` copies the C struct behind `x`. It needs `pgapi.Fields`, and is safe. Pointers inside the copy are raw, because nothing says how long they last: following one needs `pgsys.Raw`, and `ffi: Ffi {}` in `package.blood`. A parameter that may be NULL is an `Option`, so the compiler asks you to test it.

A function that wants a C string gets one from a context: `pgapi.Transaction.get_namespace_oid(cx.c_string("public")?, false)?`. In a hook, `aorta.here().cx()` is the current one.

To return a struct, put it where Postgres can keep it:

<!-- in:
fn built(cx: pgapi.MemoryContext, n: f64, m: f64) -> view pgapi.IndexBuildResult from { cx } needs { pgsys.Raw } fails { aorta.Error } {
HERE
}
-->
```blood
pgapi.IndexBuildResult.lent(cx, pgapi.put(cx, pgsys.IndexBuildResult { heap_tuples: n, index_tuples: m })?)
```

## A table of functions

A struct such as `IndexAmRoutine` has one service for the functions that it cannot do without (`IndexAmRoutine_calls`) and one for each of the others (`IndexAmRoutine_amgettuple_calls`). Their comments say what happens without them: nothing, an error when a statement wants to call it, or a call to nowhere if you leave out one of several that belong together. The last kind has an `OPEN` line with the place where Postgres calls it, and with the others that it asks for at the same time. Where Postgres calls some of them without a transaction too, those have a service of their own, such as `_DestReceiver_calls_anytime`. Here the operations have the names of the C members. `aorta` says which layer is missing. `pgapi.IndexAmRoutine_table.fill(r)` puts your functions into the struct. A handler, such as the one that `CREATE FOREIGN DATA WRAPPER` names, returns its address as a `pgsys.Datum`. [`examples/given`](../examples/given) is a foreign data wrapper, and [the tests](../tool/bindgen/tests/src/callbacks.blood) have a small index access method.

## A function that Postgres finds by its name

Some functions are looked up in your library by name: the main function of a background worker, and the function with which a library says that it is an output plugin or an archive module. `@pg.export` puts one there. It makes no SQL.

```blood
/// `bgw_library_name` is `aorta.library()`, and `bgw_function_name` is "expire_main".
@pg.export(name: "expire_main", type: "bgworker_main_type")
pub fn work(arg: pgsys.Datum) needs { pgapi.Backend, pgsys.Raw } fails { aorta.Error } { .. }
```

- **`name:`** is the name in the library. Without it, that is the name of your function.
- **`type:`** is the function type in Postgres's headers. `aorta check` compares your parameters and result with it, and says what to write if they differ. A pointer to a struct is a `std.ffi.MutPtr<pgsys.X>`, or a `pgapi.X` where `pgapi` has that type. An `aorta.Context` may be one more parameter, for what you make.
- **An error** that leaves the function is raised as Postgres expects it. It ends a worker, and Postgres starts that again after `bgw_restart_time`.
- **A worker starts without a transaction**, although `needs { pgapi.Transaction }` compiles there. `BackgroundWorkerInitializeConnection` and `StartTransactionCommand` are in `pgapi.Backend`. The start gives a value that has to go to `pgapi.Backend.CommitTransactionCommand` or `pgapi.Backend.AbortCurrentTransaction`, so a forgotten end does not compile. Both need `pgsys.Raw`: they end whatever is still open. The compiler does not see whether a transaction is open: nothing of `pgapi.Transaction` may be called before the start or after the end. To have it checked, leave `pgapi.Transaction` out of what the worker `needs`, and write `provide { pgapi.Transaction } { .. }` around what runs between the two, as `examples/expire` does.
- **To wait**, `pgapi.Backend.WaitLatch` takes a latch that lasts as long as the process, since Postgres keeps it: `pgapi.lasting(..)` says so, and needs `pgsys.Raw`.

A module gives Postgres a table of functions. Write a layer for each function that it has, and return the whole table:

```blood
/// The parameters are those of 16 and later.
pub layer Archive: pgapi.ArchiveModuleCallbacks_archive_file_cb_calls {
    fn archive_file_cb(state: Option<view pgapi.ArchiveModuleState>, file: pgapi.CString, path: pgapi.CString) -> bool { copied(file, path) }
}
@pg.export(name: "_PG_archive_module_init", type: "ArchiveModuleInit")
pub fn module(cx: aorta.Context) -> pgsys.ArchiveModuleCallbacks needs { pgapi.ArchiveModuleCallbacks_table, pgsys.Raw } fails { aorta.Error } {
    pgapi.ArchiveModuleCallbacks_table.fill(cx.zeroed<pgsys.ArchiveModuleCallbacks>()?.read())
}
```

<!-- with:
fn copied(file: pgapi.CString, path: pgapi.CString) -> bool { false }
-->

Postgres 15 passes the table in, and later versions want its address. This is right for both: `aorta` writes the table where the caller wants it, or keeps it for as long as the process runs. `_PG_output_plugin_init` with the type `LogicalOutputPluginInit` works the same way. For the function that runs when the library loads, use `@pg.init`.

## A callback that you pass to a function

Some functions of Postgres take a callback and a pointer for you. Name the type of your state in the layer:

<!-- sketch -->
```blood
pub layer EachRow: callbacks.table_index_build_scan_callback {
    fn call(index: pgapi.Relation, .., mut state: Rows) fails { aorta.Error } { .. }
}
```

Then `callbacks.table_index_build_scan(heap, index, info, true, false, mut rows, .None)?` passes both the callback and your `rows`. Another type does not compile. The layer that makes the call `needs { callbacks.table_index_build_scan_callback_given }`. For a second callback of the same kind, add a name: `callbacks.table_index_build_scan_callback_count` goes with `callbacks.table_index_build_scan_count`.

## A callback for several events

Postgres calls the function of `RegisterXactCallback` at eight events, and says which by a constant. Before the commit it takes an error and there is a transaction to work in; during an abort there is neither. So each event has a service of its own, and you write a layer for those that you want:

```blood
pub layer Send: callbacks.RegisterXactCallback_callback_pre_commit needs { pgapi.Transaction } {
    fn call(arg: Option<view pgapi.Pointer>) fails { aorta.Error } { .. }
}
pub layer Forget: callbacks.RegisterXactCallback_callback_abort {
    fn call(arg: Option<view pgapi.Pointer>) { .. }
}
```

At the other events nothing happens. An error in `Forget` does not compile, and neither does `needs { pgapi.Transaction }`. The names are those of the C constants, here `XACT_EVENT_PRE_COMMIT` and `XACT_EVENT_ABORT`. A name for a second callback goes behind the event. Register it with `pgsys.RegisterXactCallback`, and give it `callbacks.RegisterXactCallback_callback_given.address()` as the function.

## What the signatures tell you

They come from Postgres's own source: who calls the function, with what, and what they do with the answer. To see one, look for its service in `src/pgapi.blood` of the generated `pgsys`.

- **No `fails`** means that Postgres calls it where it cannot take an error: in a critical section, while a transaction is aborted, while the process ends or while an error is reported. The comment above the operation says which, and through which functions. Handle the error yourself. Everywhere else you may raise one, as in C. If your code traps, that becomes a `WARNING`, and the result is zero.
- **`needs`** can have `pgapi.Transaction`, and `aorta.Spi` for [queries](queries.md), unless Postgres also calls it without a transaction. Then the compiler refuses it. `pgapi.Backend`, `pgapi.Fields`, `pgsys.Raw`, `aorta.Mem` and `aorta.Log` are always there, and `pgapi.Chain` in hooks. Services of your own are not.
- **A number that C wants through a pointer** is part of the result.
- **`OPEN`** marks what the source does not say. About memory the type is then the strict one. About errors and transactions it allows what C allows, so read the comment.

A layer must be `pub`, and each hook can have one.

**Do not use `emit_log_hook` yet.** Postgres calls it with its message still on the error stack. Every guarded call into Postgres clears that stack, so the message is lost or the server crashes, and the compiler does not stop you.
