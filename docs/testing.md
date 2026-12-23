# Tests

`pgood test` runs three kinds, all from your sources. `pgood test NAME` runs those with `NAME` in their name, `pgood test all` runs them on every major.

| Write | For | Runs |
|---|---|---|
| `test "what is true" { .. }` | code that needs no Postgres | without a server, so in no time |
| `@pg.test pub fn ..` | what your extension does in Postgres | in a session of its own, in a transaction that is rolled back |
| `@pg.test(isolated) pub fn ..` | what needs a commit, or more than one session | in a server of its own, which is thrown away. About 0.3 s each |

The servers are made for the run. Your development server is not touched.

## In a transaction

```blood
@pg.test pub fn neighbors_are_found() needs { pgood.testing.Server } fails { pgood.Error } {
    pgood.testing.Server.run("create table t (n int); insert into t values (1), (2), (null)")?
    assert pgood.testing.Server.value("select count(*) from t")? == "3"
    assert pgood.testing.Server.rows("select n, n + 1 from t")? == [["1", "2"], ["2", "3"], ["NULL", "NULL"]]
    assert pgood.testing.Server.error("select 1 / 0 from t")?.sqlstate() == "22012"
}
```

- `Server` runs SQL as a user does. Values are text, and NULL is `"NULL"`. `plan` gives what `EXPLAIN (COSTS OFF)` prints.
- `error` gives the error of a statement, and undoes what the statement did. A cancel is an error like any other here.
- A test can also call your functions directly: it is code in the same library.
- A failed `assert a == b` shows both sides.

**What a test may say of itself**, in the parentheses of `@pg.test`:

| | |
|---|---|
| `error: "text"`, `sqlstate: "22012"` | It must end with this error. `error` is a part of the message |
| `conf: "work_mem=1MB, jit=off"` | Settings of the server. Tests with the same ones share a server. A hook that must be there from the start, or a worker, needs `conf: "shared_preload_libraries=my_extension"` |
| `isolated` | See below |
| `leaks: "why"` | It leaves something behind that Postgres frees only later. Otherwise that is a failure |

## With commits and more sessions

An isolated test is not rolled back. `pgood.testing.session()` opens another connection to its server, as the same user:

```blood
@pg.test(isolated) pub fn one_waits_for_the_other() needs { pgood.testing.Server, pgood.testing.Sessions } fails { pgood.Error } {
    pgood.testing.Server.run("create table t (n int); insert into t values (1)")?
    let a = pgood.testing.session()?
    let b = pgood.testing.session()?
    a.run("begin; update t set n = n + 1")?
    b.start("update t set n = n * 10 returning n")?
    a.until("select exists (select from pg_stat_activity where wait_event_type = 'Lock')")?
    a.run("commit")?
    assert b.finish()? == [["20"]]
}
```

- `run`, `value`, `rows` and `error` are those of `Server`, but each statement commits, unless you write `begin`.
- **`until`** asks again and again until the answer is true. Use it to wait for a background worker, not a pause. The test's time limit ends it: 30 seconds, or `--timeout`.
- **`start`** does not wait for the statement, and `finish` gives its rows.
- **`notifications`** gives what `LISTEN` has brought since the last time, and **`notices`** the notices and warnings.
- What `Server` did is committed as soon as a session does something, so that the session sees it.
- A session ends with the test.

[`announce`](../examples/announce) tests `NOTIFY` this way, and [`expire`](../examples/expire) a background worker.

## Upgrades

When there is an earlier version, `pgood test` also checks that updating from it gives what a new extension has. `pgood upgrade` writes the script for that: [Releases and upgrades](upgrades.md).
