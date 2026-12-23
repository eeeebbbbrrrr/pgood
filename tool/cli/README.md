# pgood

The command that extension authors use. So far it has one subcommand, `test`. [06](../../docs/plan/06-tooling-and-testing.md) specifies the rest; [section 8.7](../../docs/plan/06-tooling-and-testing.md#87-what-exists) says where the program stands.

You need [the Blood that PGOOD needs](../../tool/blood/README.md) on your `PATH`, clang, and a Postgres install with server headers.

```sh
cd tool
blood pkg fetch                                    # once: three of Blood's own packages
blood test                                        # the tool's own tests
blood build pgood.main -o ../.dev/bin/pgood        # anywhere below the repository: it looks for runtime/ above itself

cd ../runtime/tests                                # the first project that uses it: the tests of the runtime
export PGOOD_PG_CONFIG=/path/to/17/bin/pg_config:/path/to/18/bin/pg_config
../../.dev/bin/pgood test                          # the default major
../../.dev/bin/pgood test all trap --release       # every major, tests with "trap" in their name
```

[`tool/linux/run`](../linux/run) runs all of PGOOD's tests on Linux, in a container with Postgres 15 to 19. It needs only Docker.

A project has a `pgood.toml` with at least `[postgres] versions = [17, 18]`, a `package.blood` that depends on `pgsys`, and sources in `src/`. A test looks like this:

```blood
@pg.test(sqlstate: "22012", error: "division by zero")
pub fn dividing_by_zero() needs { pgsys.Raw } fails { pgood.Error } { .. }
```

`bindings/` and `cache/` in `~/.pgood` (or `PGOOD_HOME`) are shared by all projects and can be deleted at any time. So can a project's `.pgood/`.
