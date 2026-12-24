# Tests

`aorta test` runs three kinds, all from your sources. `aorta test NAME` runs those with `NAME` in their name, `aorta test all` runs them on every major. The last line then says where they passed and where not, and a major for which the code does not compile counts as failed.

| Write | For | Runs |
|---|---|---|
| `test "what is true" { .. }` | code that needs no Postgres | without a server. After a change to the code, Blood needs a few seconds to read it again, however few tests run |
| `@pg.test pub fn ..` | what your extension does in Postgres | in a session of its own, in a transaction that is rolled back |
| `@pg.test(isolated) pub fn ..` | what needs a commit, or more than one session | in a server of its own, which is thrown away. About 0.3 s each |

**Where they go.** Blood leaves files called `*_tests.blood`, `*_test.blood` and `*_spec.blood` out of the library. So an `@pg.test` cannot be in one (PG0103): put it beside the code, or in a file such as `src/server_checks.blood`. A `test`, and the models and properties for [`verify`](#for-every-case-not-only-yours), can be in any file; those that use `verify` must be in one of these, such as `src/model_tests.blood`, because the library has no `verify`.

A `test` that has passed runs again only once something that it reaches has changed: the report counts it as `cached`. One that uses [`verify`](#for-every-case-not-only-yours) always runs.

The servers are made for the run. Your development server is not touched.

## In a transaction

```blood
@pg.test pub fn neighbors_are_found() needs { aorta.testing.Server } fails { aorta.Error } {
    aorta.testing.Server.run("create table t (n int); insert into t values (1), (2), (null)")?
    assert aorta.testing.Server.value("select count(*) from t")? == "3"
    assert aorta.testing.Server.rows("select n, n + 1 from t")? == [["1", "2"], ["2", "3"], ["NULL", "NULL"]]
    assert aorta.testing.Server.error("select 1 / 0 from t")?.sqlstate() == "22012"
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

An isolated test is not rolled back. `aorta.testing.session()` opens another connection to its server, as the same user:

```blood
@pg.test(isolated) pub fn one_waits_for_the_other() needs { aorta.testing.Server, aorta.testing.Sessions } fails { aorta.Error } {
    aorta.testing.Server.run("create table t (n int); insert into t values (1)")?
    let a = aorta.testing.session()?
    let b = aorta.testing.session()?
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

## For every case, not only yours

Blood's package `verify` tries many cases for you. aorta has the one that fits its Blood. A new project names it in `package.blood`; in an older one, add the line:

```text
test_deps: [Dep { name: "verify" }]
```

Its use is in ordinary tests:

```blood
fn quoted(s: str) -> str { "'${s.replace("'", "''")}'" }
fn unquoted(s: str) -> str { s[1..s.len() - 1].clone().replace("''", "'") }

test "a quoted text comes back" {
    verify.property(seed: 1, trials: 1000) { mut t =>
        let s = t.draw<str>()
        unquoted(quoted(s)) == s
    }
}
```

- **A property** gets values that are made up, and when one fails, `verify` looks for the smallest that does. It samples and proves nothing.
- **A model** is for what happens at the same time, such as two sessions that lock and write. You write down the steps that each can take and what must always be true, and `verify` tries every order. That proves the model, not that your code does the same steps. [`bank`](../examples/bank) proves the order of locks in a transfer of money this way.

A proof is a test: `aorta test NAME` runs it, without a server. `aorta build` and `aorta run` do not run it, and nothing of `verify` is in your library.

## SQL files with their output

For what users see in psql, such as the layout of a result, a `NOTICE` or an error with its caret, write a file of SQL, and let aorta keep what it prints:

```text
tests/regress/setup.sql            what all files need: tables, settings of the database. May be missing
tests/regress/sql/basics.sql       a test
tests/regress/expected/basics.out  what it prints, commands included
```

```sh
aorta regress                      # run them all, and show what differs
aorta regress 17 basics            # one, on another major
aorta regress --accept             # make what they print now the expected output
```

A new file has no output yet: it is shown, and `--accept` writes it. Read it before you commit it. Every file runs in its own copy of a database in which the extension has been created and `setup.sql` has run, so their order does not matter, and nothing has to be cleaned up.

If majors print something different, `aorta regress all --accept` writes `basics.out` with what most of them print, and a `basics.pg15.out` for one that differs.

Leave out what changes from run to run: sort with `order by`, use `explain (costs off)`, print no OIDs. The time zone is UTC. Files from `pg_regress` and `cargo pgrx regress` can be used as they are, but without `create extension` for this one, and a file that needs what another made has to make it itself.

## How fast it is

A `@pg.bench` function runs its work as often as `next` says:

```blood
@pg.fn pub fn greet(name: str) -> str { "Hello, $name" }
@pg.bench pub fn greets(mut b: aorta.testing.Bench) {
    while b.next() { b.keep(greet("you").len()) }
}
```

```text
$ aorta bench
pg18  shop  release
  greets                        7.72 ns   7.62 ns to 7.92 ns
```

That is the time of one round: the median, and between which times the middle half of all samples lies. What is before the loop is not timed. `keep` uses a number that came out of the work, because a release leaves out work whose result nobody uses. The function can take an `aorta.Context` too, and need what any function needs, such as `aorta.testing.Server` for SQL. What it does to the database is undone.

```sh
aorta bench --save before          # keep the times
aorta bench --compare before       # after a change: faster, slower, or no clear difference
aorta bench --compare last greet   # with the run before, and only some
```

It measures a release, in an optimized Postgres without assertions if aorta built yours. Do it on a machine that does nothing else.

## Upgrades

When there is an earlier version, `aorta test` also checks that updating from it gives what a new extension has. `aorta upgrade` writes the script for that: [Releases and upgrades](upgrades.md).
