# pgood

The command that extension authors use. It sets up Postgres, runs development servers and runs tests; it does not build or install extensions yet. [06](../../docs/plan/06-tooling-and-testing.md) specifies the rest; [section 8.7](../../docs/plan/06-tooling-and-testing.md#87-what-exists) says where the program stands.

You need [the Blood that PGOOD needs](../../tool/blood/README.md) on your `PATH`, and clang. Postgres is optional: `pgood init` builds it.

```sh
cd tool
blood pkg fetch                                    # once: three of Blood's own packages
blood test                                        # the tool's own tests
blood build pgood.main -o ../.dev/bin/pgood        # anywhere below the repository: it looks for runtime/ above itself

../.dev/bin/pgood init 18                          # once: download and build Postgres 18, about a minute
cd ../runtime/tests                                # the first project that uses it: the tests of the runtime
../../.dev/bin/pgood test                          # the default major
../../.dev/bin/pgood test all trap --release       # every major, tests with "trap" in their name

cd ../../tool/testing/live                         # the runner itself, on a project that goes wrong
PGOOD=$PWD/../../../.dev/bin/pgood blood test
```

[`tool/linux/run`](../linux/run) runs all of PGOOD's tests on Linux, in a container with Postgres 15 to 19. It needs only Docker. `PGOOD_LIVE=1 tool/linux/run` also builds a Postgres and runs development servers; without Docker: `PGOOD_LIVE=/an/empty/directory blood test --tag live`.

## Postgres installs

```sh
pgood init 18                       # the latest 18; also 18.6, or `all` for 15 to 19
pgood init /path/to/17/bin/pg_config        # an install that you have. PGOOD never writes to it
pgood init                          # what is in /usr/lib/postgresql and on PATH
pgood pg list
pgood pg rebuild 18 --cassert off --configure-flag=--with-openssl
pgood pg remove 18
```

Builds have debug symbols and Postgres's assertions. `~/.pgood/config.toml` lists the installs. `PGOOD_PG_CONFIG` replaces that list for one command, and so does `--pg-config` for `test`.

## Development servers

```sh
pgood start                         # this checkout's server for the default major; also `17`, `all`
pgood connect                       # psql on it; starts it if needed. One statement: pgood connect -c 'select 1'
eval "$(pgood env)"                # PGHOST, PGPORT, PGUSER and PGDATABASE for other clients
pgood restart --conf work_mem=64MB  # kept for later starts
pgood status --all                  # the servers of every checkout
pgood stop
```

Each checkout has its own server for each major, with its own data, port and copy of what an extension installs, so two checkouts or worktrees never meet. Over TCP, every user of the machine can connect as superuser. On a shared machine, put this into `~/.pgood/config.toml`:

```toml
[servers]
tcp = false
```

With `--json`, every result is one JSON object on a line of standard output. Exit status: 0 done, 1 it ran and failed, 2 wrong usage or configuration, 3 something is missing, 4 a bug in PGOOD.

## Tests

A project has a `pgood.toml` with at least `[postgres] versions = [17, 18]`, a `package.blood` that depends on `pgsys`, and sources in `src/`. A test looks like this:

```blood
@pg.test(sqlstate: "22012", error: "division by zero")
pub fn dividing_by_zero() needs { pgsys.Raw } fails { pgood.Error } { .. }
```

`bindings/` and `cache/` in `~/.pgood` (or `PGOOD_HOME`) are shared by all projects and can be deleted at any time. So can a project's `.pgood/`.
