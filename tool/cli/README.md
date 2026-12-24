# aorta

The command that extension authors use. It starts projects, builds extensions, runs them in development servers, tests and installs them, and sets up Postgres.

[docs/install.md](../../docs/install.md) says how people will get a release. To build it from this repository, you need [the Blood that Aorta needs](../../tool/blood/README.md) on your `PATH`, and clang. Postgres is optional: `aorta init` builds it.

```sh
cd tool
blood pkg fetch                                    # once: three of Blood's own packages
blood test                                        # the tool's own tests
blood build aorta.main -o ../.dev/bin/aorta        # anywhere below the repository: it looks for runtime/ above itself

../.dev/bin/aorta init 18                          # once: download and build Postgres 18, about a minute
cd ../runtime/tests                                # the first project that uses it: the tests of the runtime
../../.dev/bin/aorta test                          # the default major
../../.dev/bin/aorta test all trap --release       # every major, tests with "trap" in their name
```

[`tool/testing/live/run`](../testing/live/run) runs that `aorta` as people use it: from `new` to a query, on tests that fail, crash and hang, through upgrades, on wrong programs, on the code in `docs/`, and in an editor's session. Run it after a change to any of these. It needs Postgres 15 to 19, from `aorta init all` or from `AORTA_PG_CONFIG`, and says so if one is missing. All of it takes minutes, because it builds dozens of extensions; `tool/testing/live/run src/lsp_tests.blood` runs one file, and `AORTA=/another/aorta` tries another program. A test may take half an hour, or `LIVE_TIMEOUT` seconds: that is only for one that hangs.

[`tool/linux/run`](../linux/run) runs all of Aorta's tests on Linux, in a container with Postgres 15 to 19. It needs only Docker. `AORTA_LIVE=1 tool/linux/run` also builds a Postgres and runs development servers; without Docker: `AORTA_LIVE=/an/empty/directory blood test --tag live`.

## An extension

```sh
aorta new geo && cd geo
aorta run                           # build, create the extension in a server of this checkout, open psql
aorta run -c "select greet('you')"  # the same, for one statement
aorta check all                     # mistakes in all of the code, on every major
aorta test all                      # tests on every major
aorta expand                        # the SQL script; --source, --glue and --c show the rest
aorta install                       # a release build, into your own Postgres; --dry-run shows where
aorta package                       # an archive for people without aorta, in dist/
aorta release                       # record this version, so that later ones can be upgrades from it: docs/upgrades.md
aorta upgrade                       # write the upgrade script from the last release, and prove it in a server
aorta clean                         # remove what was built; the next build makes it again
```

After an edit, `aorta run` takes under a second. If the SQL of the extension has changed, it is created again, and its own tables start empty. Yours stay; if they use something of the extension, `run` says so and changes nothing. `--fresh` starts with an empty database. A mistake is shown at its line in your file:

```text
src/geo.blood:4:31: cuont is not bound [unbound_name]
  4 | pub fn a(count: i32) -> i32 { cuont + 1 }
    |                               ^
```

### What can I call, and how?

```sh
aorta show table_open               # its signature, its rules in words, what nobody checks, and a call
aorta show syscache                 # a part of a name lists what there is
aorta show aorta                    # all that aorta itself offers, and the annotations: docs/reference.md
aorta show aorta.TimestampTz        # a type, with its fields and operations
aorta show 15 timestamp2tm --json   # for another major; for programs
```

It knows all of `pgapi` (Postgres's functions, with their rules in the types), `pgsys` (the same with C's pointers, and everything else in the headers) and `aorta`. With `std.` in front, as in `aorta show std.text.find`, also Blood's own library.

`aorta.toml` says what the extension is. Only `[postgres]` is required:

```toml
[extension]
version = "0.1.0"                   # also name, comment, schema, requires, relocatable, superuser, trusted, versioned_library
[postgres]
versions = [17, 18]
default = 18
[run]                               # the development server
create = ["hstore"]                 # extensions to create first
conf = { work_mem = "64MB" }
[bindings]                          # more C to call than Postgres's headers for extensions
headers = ["shape.h"]               # as `#include` has it
include_dirs = ["c"]                # in the project, or an absolute path
macros = { ShapeArea = "int32 (Shape *shape)" }
```

`pgsys` then has the types, constants, inline functions and macros of `shape.h` too. A function that is only declared there is left out unless the server has it. `macros` gives the types of a macro with arguments, which C does not say; those of Postgres are known. A change of a header makes new bindings.

### In an editor

```sh
aorta lsp                           # a language server, for the default major; an editor starts it
aorta lsp 15                        # for another major
```

[Editors](../../docs/editors.md) has the settings for Neovim and VS Code.

## Postgres installs

```sh
aorta init 18                       # the latest 18; also 18.6, or `all` for 15 to 19
aorta init /path/to/17/bin/pg_config        # an install that you have. Aorta never writes to it
aorta pg install 18                 # the latest minor, also where an older 18 is in use; `doctor` says when there is one
aorta init                          # what the system has: packages, Homebrew, Postgres.app, PATH
aorta pg list
aorta pg rebuild 18 --cassert off --configure-flag=--with-openssl
aorta pg remove 18
```

A build is for debugging: symbols, Postgres's assertions, memory with random contents, and no optimization. All of `contrib` is in it, except what needs a library or a language that you ask for, such as `pgcrypto` with `--configure-flag=--with-openssl`.

With `--release`, `aorta run`, `test`, `build`, `regress` and `bench` use a second build of the same version and features, optimized and without assertions. It is made when it is first needed, in `~/.aorta/pg/18/18.7-release`. The server keeps its data, port and databases: `aorta run --release` stops it and starts it again with the other build, and `aorta run` goes back. A Postgres that aorta did not build is used as it is.

 `~/.aorta/config.toml` lists the installs. `AORTA_PG_CONFIG` replaces that list for one command, and so does `--pg-config` for `test`.

## Development servers

```sh
aorta start                         # this checkout's server for the default major; also `17`, `all`
aorta connect                       # psql on it; starts it if needed. One statement: aorta connect -c 'select 1'. psql's own arguments: aorta connect -- -q -f x.sql
eval "$(aorta env)"                # PGHOST, PGPORT, PGUSER and PGDATABASE for other clients
aorta restart --conf work_mem=64MB  # kept for later starts
aorta status --all                  # the servers of every checkout
aorta stop
```

Each checkout has its own server for each major, with its own data, port and copy of what an extension installs, so two checkouts or worktrees never meet. Over TCP, every user of the machine can connect as superuser. On a shared machine, put this into `~/.aorta/config.toml`:

```toml
[servers]
tcp = false
```

With `--json`, every result is one JSON object on a line of standard output. Exit status: 0 done, 1 it ran and failed, 2 wrong usage or configuration, 3 something is missing, 4 a bug in Aorta.

## Tests

`aorta test` runs the `test` blocks of your source with Blood, and `@pg.test` functions in a server where the extension has been created:

```blood
@pg.test(sqlstate: "22012", error: "division by zero")
pub fn dividing_by_zero() needs { pgsys.Raw } fails { aorta.Error } { .. }
```

`aorta regress` runs the SQL files of `tests/regress/sql` and compares what psql prints with `tests/regress/expected`; `--accept` writes that. [Tests](../../docs/testing.md#sql-files-with-their-output) has the rules.

`aorta bench` times `@pg.bench` functions in a release; `--save NAME` and `--compare NAME` tell what a change did. [Tests](../../docs/testing.md#how-fast-it-is) shows one.

## Shipping

`aorta package` builds for a Postgres that people run: the one of this system, or that of `--pg-config`, and never one that aorta built. It needs the headers of that Postgres. Its archive fits the servers that have the same major, system and an equal or newer glibc. So for Linux, run it on the oldest distribution that you ship for. In the archive are the extension, `install.sh`, a manifest and the licenses of what is linked in. A second archive has the line numbers for debuggers. If the library needs something that Postgres only got in a minor release, `build --release`, `install` and `package` name the oldest minor on which it loads. The library runs on every processor of its kind, holds no path of your machine, and comes out the same each time.

### One library, or one for each version

The library of `geo` is `geo.so`, and a new version takes its place. With `--versioned`, `aorta package` and `aorta install` call it `geo-1.1.so`, and it stands beside `geo-1.0.so`. The source is the same for both, so this is for those who run the servers to choose. `versioned_library = true` in `aorta.toml` makes it the default, which `run` and `test` follow too, and `--no-versioned` is the other way.

- **Without the version**, which is the usual way: every database of the server has the new library from its next session on, also before its `ALTER EXTENSION geo UPDATE`. Old files do not pile up, and `shared_preload_libraries` stays as it is.
- **With it**, a database keeps the library that it has until its own `ALTER EXTENSION geo UPDATE`. This is for a server with many databases whose owners update when they want to, and for keeping a version that works until the new one has proven itself. Remove an old version's files when no database uses it: `select distinct probin from pg_proc` in each says so.

Updates work from either kind to the other, but only together with a new version, since `ALTER EXTENSION UPDATE` does nothing without one. Every upgrade script begins by moving all functions of the extension to the new library.

An extension with settings, hooks or workers can be in a session only once. A session that has used 1.0 gets an error from the update to 1.1, which says to reconnect. If the server itself loads the library, `shared_preload_libraries` must name `geo-1.1`, and the server needs a restart, before any database can update. So for such an extension all databases of a server move at the same time. `aorta package` says when that is so. In your own code, `aorta.library()` is the name, such as for `bgw_library_name`.

`install.sh --remove` leaves alone what another version has put there since. Postgres has one control file for an extension, that of the version installed last. After removing 1.1, run `install.sh` of 1.0 again to have its control file back; databases on 1.0 go on working meanwhile.

## When something is wrong

`aorta doctor` looks at everything that aorta needs and says how to get what is missing. Put its output into bug reports. `aorta clean --shared` empties the shared `bindings/` and `cache/` in `~/.aorta` (or `AORTA_HOME`), which are made again when needed, and removes the servers of checkouts that are gone; `--dry-run` shows what would go.
