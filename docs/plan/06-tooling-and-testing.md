# 06. Tooling and testing

This document specifies the `pgood` command, the development environment it manages, the test framework, packaging and the bootstrap order. It owns R7, R9 and R16, and applies R8 and R10 to tooling. It follows [00-architecture.md](00-architecture.md); where they once differed, [section 18](#18-conflicts-with-the-architecture-settled) says how it was settled.

**Evidence.** Blood 0.0.19; compiler, std and packages cited at commit `ffbc467`; pgrx 0.20.1; Postgres 15.19, 16.15, 17.11, 18.6 and 19rc1. Paths are relative to those repositories. **RAN** means compiled and executed on macOS arm64. **VERIFIED** means read at the symbol cited. **ASSUMED** claims have a probe in [section 16](#16-probes). Linux is untested throughout.

## 1. Decisions at a glance

| # | Decision | Section |
|---|---|---|
| T1 | One binary, `pgood`, written in Blood. It drives the pinned `blood`, `clang`, `make`, `curl` and Postgres's own programs, and reimplements none of them. | 2, 4 |
| T2 | A project pins its tool version in `pgood.toml`. At first a mismatch is an error that names the fix; a launcher that runs the pinned release comes later. | 2.3 |
| T3 | All shared state is under `~/.pgood`. All project state is under `.pgood/`. `~/.pgrx` is never written. | 3 |
| T4 | Postgres installs are read-only to PGOOD. Development and tests use a private **image**: a relocated copy of the install that costs 10 to 12 MB. Only `pgood install` writes to a real install. | 5.4 |
| T5 | Each checkout has its own dev server, data directory, installed files and port per major. Dev servers listen on `localhost` and a Unix socket; test servers use a socket only. | 5.5 |
| T6 | Annotated source is read with a small lexer of our own. Blood cannot link its compiler as a dependency. | 4.4 |
| T7 | `pgood test` runs pure tests through `blood test`, which may cache them, and server tests through its own runner, which never caches. | 8 |
| T8 | Server tests install the same extension SQL that ships. Test functions are created afterwards by a separate script and never belong to the extension. | 8.3 |
| T9 | Each server test runs in a transaction that is rolled back, in a cluster cloned fresh for that run. | 8.4 |
| T10 | Every guarded call can be made to fail on demand, and the suite does so systematically. | 10 |
| T11 | Downloads use `curl` and a checksum, because Blood's TLS is unaudited. | 5.2 |
| T12 | Release packages for x86-64 target the baseline CPU, not Blood's AVX2 default. | 12.3 |

## 2. The command

### 2.1 Coming from cargo-pgrx

| cargo-pgrx | pgood | Difference |
|---|---|---|
| `init` | `init` | Also installs the pinned Blood. Each major can be added later with `pg install`. |
| `new` | `new` | |
| `run`, `connect`, `start`, `stop`, `status` | same | Adds `restart`. Runs from an image, not from the install. |
| `test` | `test` | Runs pure and server tests; accepts several majors and `all`. |
| `regress` | `regress` | |
| `bench` | `bench` | |
| `install`, `sudo-install` | `install`, `install --sudo` | |
| `package` | `package` | A tar with a script that installs it. |
| `upgrade` | none | Change `pgood = ".."` in `pgood.toml`; the next command says how to get that release. `pgood upgrade` is about the extension's own versions. |
| `get`, `info` | `doctor` | | Section 5.6. |
| features `pg15` to `pg19` | none | The major is an argument. `@pg.only` selects code. |
| rust-analyzer | `lsp` | PGOOD needs its own proxy (section 7). |
| `cargo check`, `cargo expand` | `check`, `expand` | Blood cannot read annotated source, so these are PGOOD's. |
| none | `clean`, `pg`, `--completions` | |

### 2.2 Commands

Common flags: `-C DIR` (project directory), `--member NAME` (workspace member), `-v`/`-vv` (show, then trace, external commands), `--json`, `--color WHEN`, `--offline`, `--yes`. A **selector** is `17`, `pg17`, `17.11`, `all` or `default`, anywhere among the positional words, or after `--pg`. Anything else is a name filter. A selector outside `pgood.toml` is an error, never a filter. With no selector, the default major is used.

| Command | Flags | Behavior |
|---|---|---|
| `init [WHAT...]` | `--cassert on\|off`, `--configure-flag F`, `-j N`, `--offline` | A major, a version or `all` is downloaded and built; the path of a `pg_config` registers that install. Without either, registers what the machine has. A second run repairs what is missing. |
| `pg list\|install\|remove\|rebuild [SEL]` | as `init` | Manages single installs. `remove` deletes an install that PGOOD built, unless a server uses it, and only forgets a registered one. |
| `new NAME [SEL...]` | `-C DIR`; later `--template T` | Writes a project from `templates/basic` (section 13.1), for the majors named or all that are set up. |
| `check [SEL...]` | later `--watch`, `--deny-warnings` | Reads all of the author's code, also what nothing calls yet, for each major. No link, no server. |
| `build [SEL...]` | `--release`; later `--sanitize asan\|ubsan`, `--emit-commands` | Produces `.pgood/pgNN/out/dev` or `release`: library, control file, script. Looks only at code that SQL can reach. |
| `expand [SEL...] [NAME...]` | `--sql` (the default), `--source`, `--glue`, `--c`; later `--diff SEL2` | Prints what pgood makes of the source, all of it or what has a name in it. The glue is laid out for people, with where it comes from above each function (`tool/schema/src/readable.blood`). Compiled is one line for each function, because a mistake in it is traced back by its line. |
| `run [SEL] [DB] [-- ARGS]` | `-c SQL`, `--release`, `--no-psql`, `--psql CMD`, `--fresh`; later `--valgrind` | Builds, installs into the dev image, starts the server, creates the extension, then execs `psql`. With `--no-psql`, several majors. `--fresh` recreates the database. |
| `connect [SEL] [DB] [-- ARGS]` | `-c SQL`, `--psql CMD`, `--instance NAME` | Starts the server if needed and execs `psql` with ARGS. Does not build. |
| `start\|stop\|restart [SEL...]` | `--conf K=V`, `--mode smart\|fast\|immediate`, `--instance NAME`, `stop --all` | `stop` and `restart` without a major mean every server of this checkout that runs. `--conf` is kept for later starts; `K=` drops it. |
| `status [SEL...]` | `--all` | This checkout's servers: PIDs, ports, sockets, stale state. `--all` covers every instance and install. |
| `env [SEL]` | | Connection variables for this checkout's server, for `eval`. |
| `test [SEL...] [FILTER...]` | `--release`, `--pure`, `--server`, `--keep`, `-j N`, `-x`, `--list`, `--seed N`, `--timeout SEC`, `--conf K=V`, `--faults`, `--sanitize`, `--valgrind`, `--runas USER`, `--pgdata DIR` | Section 8. |
| `regress [SEL...] [FILTER...]` | `--accept`, `--add NAME`, `--keep-db`, `--repeat N`, `-j N`, `--valgrind`, `--dry-run` | Section 9.1. |
| `bench [SEL] [FILTER...]` | `--group NAME`, `--compare NAME`, `--report`, `--wait SEC`, `--list`, `--dev` | Section 11. |
| `release` | `--json` | Record the install script of this version in `sql/released/`. `pgood test` then proves upgrades from it (04 section 11). |
| `upgrade [FROM]` | `--force`, `--json` | Write the missing upgrade scripts, `sql/NAME--OLD--NEW.sql`, for every major, and run each (04 section 11.5). 0: written, and equal to a new extension. 1: written, but something is for the author to decide, or differs. Nothing is written over without `--force`. |
| `install [SEL...]` | `--pg-config PATH`, `--sudo`, `--dev`, `--dry-run` | Release build by default. Writes to the real install. |
| `package [SEL...]` | `--pg-config PATH`, `-o DIR` | Section 12.2. |
| `doctor` | `--fix` | Section 5.6. |
| `show NAME.. [MAJOR]` | `--json` | The signature of a function, type or constant of `pgapi`, `pgsys`, `pgood` or `std`, its rules in words, what nobody checks, and a call. A part of a name lists. |
| `lsp` | | Section 7. |
| `clean` | `--shared`, `--dry-run` | Removes the project's `.pgood`. `--shared`: section 5.5. |
| `--completions SHELL` | | For bash, zsh or fish, from `std.cli`. |

**Left out, because nobody would miss them:** `info` and `get` (`doctor`, `env` and `--json` say the same), `vendor` (each release stays in `~/.pgood/releases`, so a project builds as it did), cargo-pgrx's `upgrade` (one line in `pgood.toml`), `doctor --fix` (it prints the command, and most need root).

Exit status: 0 success; 1 the command ran and found failures; 2 bad usage or configuration; 3 a required tool or install is missing; 4 internal error. `--json` writes one object per event to stdout, each with a format version and an `event` name; human text goes to stderr.

Raw `blood` flags are not forwarded wholesale. `[build] blood_flags` in `pgood.toml` accepts a reviewed list (`--opt`, `--lto`, `--pgo`), because an arbitrary flag such as `--emit` or `--rt-prefix` breaks the link model.

### 2.3 Versions of the tool itself

`pgood.toml` names the release that a project is for: `pgood = "0.1.0"`, which `pgood new` writes. Another release stops with exit status 2 and prints the line of the file, the command that installs the right one, and the line to change instead. Without the key any release takes the project. Each release has its own directory and brings its own Blood, so several can be there at once.

After 1.0, `pgood` on `PATH` can be a launcher that starts the release which the project names (TOOLING-8b); no project has to change for that.


## 3. State on disk

### 3.1 Shared: `~/.pgood` (override with `PGOOD_HOME`)

```text
~/.pgood/
  config.toml                 registered installs and user preferences
  releases/0.1.0/             what the archive holds (12.4), Blood included
  pg/17/17.11/                bin, lib, share, include       built by us
  bindings/<fingerprint>/     generated `pgsys`, `pgapi` and C wrappers, one per install (01, section 9)
  instances/<name>-<id>/17/   image/, data/, server.conf, server.log, server.json: one per checkout and major (5.5)
  run/                        sockets of the development servers
  cache/downloads/            verified archives
  cache/initdb/<key>/         template data directories
  cache/shims/<key>/          compiled C wrappers (6.3)
  cache/blood/                Blood's own user cache
  locks/
```

- Blood's user cache follows `XDG_CACHE_HOME` (`host_user_cache_dir` in `compiler/drive_core/host_path.blood`, VERIFIED). The tool sets it for child processes, so a developer's own Blood is undisturbed.
- A release runs its own `blood` by absolute path. Only a build from the repository takes the one on `PATH`. `PGOOD_BLOOD` wins over both. Nothing edits a shell profile.
- `~/.pgrx` is not read automatically. `pgood init ~/.pgrx/17.5/pgrx-install/bin/pg_config` registers that install read-only. Because of T4, using it cannot change it.
- Existing data directories are never adopted. PGOOD only starts data directories it created. Each has a `server.json` beside it, written before the data.

### 3.2 Per project: `.pgood/`

```text
.pgood/
  .gitignore                  contains "*"
  pg17/
    ws/  test-ws/             generated Blood workspaces, for `build` and `run`, and for `test`
      .blood/                 this major's Blood store
    out/dev/  out/release/  out/test-dev/  out/test-release/
        geo.so                the library; .dylib on macOS from 16
        geo.control  geo--1.0.0.sql
        obj/                  Blood's archive, entries.c and its object
        built                 the key of all of the above, written last
    checked                   the key of the last `check` that found nothing
    test-image/               the install that tests run in (5.4)
    test/                     clusters and logs of the last failed or kept run
    build.lock  test.lock
```

On macOS, Postgres 15 loads `.so` and 16 and later load `.dylib` (RAN). The tool takes the suffix from the install's `Makefile.global`, never from the OS.

**Disk.** The small A1 workspace used 79 MB per major, 72 MB of it Blood's build cache (RAN). Five majors cost about 400 MB before the author's code. `blood cache prune --max-gb` exists (VERIFIED). The tool runs it per store after a build when `.blood` passes `[cache] max_gb_per_major`, default 1.

### 3.3 `pgood.toml`

```toml
pgood = "0.1.0"                     # exact release

[extension]                         # control-file fields; meaning owned by 04
name = "geo"
version = "1.0.0"
comment = "Points and distances"
relocatable = false

[postgres]
versions = [15, 16, 17, 18, 19]
default = 18

[run]                               # dev server
database = "geo"
create = ["pg_stat_statements"]     # CREATE EXTENSION first
with = ["../geo_index"]             # sibling PGOOD projects to build and install too
conf = { log_min_messages = "debug1" }

[test]
jobs = 8
timeout = 30
conf = { shared_preload_libraries = "geo" }

[test.pg15]                         # overrides for one major
skip_regress = ["merge_support"]

[build]
sql_dir = "sql"
c_flags = []                        # for the author's own C, not for PGOOD's
blood_flags = []

[package]
license = "PostgreSQL"
maintainer = "Name <name@example.org>"
files = { "doc" = ["README.md"] }

[[library]]                         # shared PGOOD library (00 section 7)
name = "geotypes"
git = "https://example.org/geotypes"
rev = "0123456789abcdef0123456789abcdef01234567"
unsafe = true
```

`[[library]]` comes after the first release (TOOLING-23, [PLAN.md](PLAN.md) M8). Until then the key is refused with that explanation. There is no equivalent of Cargo's features: code is gated by major only. `@pg.only(feature: ..)` is reserved for it, so adding it later breaks nobody.

Unknown keys are errors with a suggestion. The tool edits the file with `pkg/toml`, which keeps comments and layout (RAN: one value changed, a trailing comment survived). `package.blood` stays the author's Blood manifest; the two files share no fields. If `name` is absent, the package name is used.

## 4. The tool as a Blood program

### 4.1 What std and pkg provide (R9)

| Need | Source | Evidence |
|---|---|---|
| Subcommands, flags, help, suggestions, completions | `std.cli`, `@derive(cli.Command)` | RAN |
| Run programs, capture, stream, time out | `std.sys.Process`, `spawn_io` | RAN |
| Start a server that outlives the tool | `SpawnOptions { detached: true }`, `IoChild.detach` | RAN |
| Replace the process with `psql` | `std.sys.exec_replace` | RAN, with `std.sys.ProcSys` provided at `main` and `ffi: Ffi {}` in the manifest |
| Files, atomic writes, locks | `std.sys.Fs`, `AtomicFile`, `Fs.with_lock` | RAN. A lock is released when its holder is killed. Symlinks and fsync: VERIFIED, `std/sys/fs.blood`. |
| Signals, terminal check, port search | `std.sys.Signals`, `std.sys.Stdio`, `std.sys.Net` | RAN |
| gzip and tar | `std.compress.gzip`, `pkg/tar` | RAN: 2,397 entries, 156 MB unpacked, 0.36 s. The probe uses an archive it makes itself. |
| bzip2 | none | Not needed: Postgres publishes `.tar.gz`. |
| TOML with edits | `pkg/toml` | RAN |
| JSON | `std.json` | RAN |
| Postgres client | `pkg/pg` | RAN, with limits below |
| Unified diffs | `pkg/diff` | RAN: `patch` accepts them |
| ELF, Mach-O, DWARF lines | `pkg/binfmt` | VERIFIED |
| File watching, directory walking | `pkg/watch`, `pkg/walk` | VERIFIED |
| HTTPS | `pkg/http` over `pkg/tls` | Exists, but its README calls it unaudited and not for production. Not used. |
| Reading Blood source | our own, `tool/source` | RAN (4.4) |

Limits found:

1. `std.compress.gzip` stops at 64 MiB of output by default. The Postgres archive is larger, so the decoder is built with an explicit `max_out`, set to 1 GiB.
2. `pkg/pg` opens TCP connections only, but accepts an existing descriptor: `pg.connect_with_stream(conf, pg.TcpTransport.new(move fd))` with `fd` from `std.sys.Unix.connect` works (RAN).
3. `pg.ServerError` has no fields for context, source file, line or routine (VERIFIED, `pkg/pg/error.blood`). Tests need them. We propose the fields upstream; until then `tool/vendor` holds a patched copy of the package, MIT notice kept.
4. `std.sys.argv_command` discards standard output. To capture it, set `cmd.stdout = .Capture` (RAN).
5. A time limit on `Process.run_status` also kills the program's children (RAN), so a server is always started detached.
6. A forked task cannot call `std.sys.Unix.connect`, because that service is not `shareable`, and `fork` does not take a moved linear value (RAN: both refused). The runner's main task opens every connection and passes them to its tasks through a channel. This applies to `-j N` and to the watchdog in 8.4.
7. `pkg/*` and the compiler source are not in Blood's release archive. Building the tool needs the Blood repository at the pinned commit. `tool/blood/build.sh` keeps it beside the compiler, and the probes read its location from `BLOOD_SRC`.

### 4.2 Packages

[PACKAGES.md](PACKAGES.md) lists the packages of `tool/` and what each does. Specs: `headers`, `rules` and `bindgen` in 01 and 07, `analyze` in 07, `source` here (4.4), `schema` in 04, the rest here.

Rules:

- Everything below `cli` is a library that takes services. `project`, `source` and `link` planning are pure: they return a plan, and one executor runs it. `--dry-run`, `--emit-commands` and unit tests read the plan.
- Every external command goes through one service, so tests can replace it:

```blood
pub service Tools {
    fn run(cmd: std.sys.Command) -> std.sys.Output from {} fails { ToolError };
}
```

- User mistakes are `fails` values with a location and a hint. A trap in the tool is a bug; the launcher prints the version and how to report it.

This compiled, and its test passed (RAN):

```blood
@derive(cli.Command)
@cli.Command(name: "pgood")
pub enum Cmd {
    /// Run pure and in-server tests.
    Test {
        /// Majors (`pg17`, `all`) and name filters, in any order.
        @cli.Command(positional: true) words: Vec<str>
        @cli.Command(short: "r") release: bool
        /// Keep the cluster and its logs after the run.
        keep: bool
        /// Parallel sessions.
        @cli.Command(short: "j") jobs: Option<u16>
    }
}
```

### 4.3 External programs

| Program | Used for | Minimum |
|---|---|---|
| `blood` | check, build, test, lsp | the one in the archive |
| `clang` | wrappers, entry points, final link, and the last step of Blood | 16. The tool takes `clang`, or if that is older the newest of `clang-24` to `clang-16`, or `PGOOD_CLANG`. Debian 12's `clang` is 14, so there it is `clang-16`. |
| `nm`, `objcopy`, `objdump` | exports, packages, on Linux | binutils |
| `ld.lld`, optional | faster release builds, on Linux (6.2) | the clang's own version |
| `make`, `perl`, `bison`, `flex` | building Postgres from source | as Postgres documents |
| `curl` | downloads | any with `--proto` |
| `psql`, `initdb`, `pg_ctl`, `pg_config` | servers and sessions | from the install |
| `git` | `[[library]]` sources | 2.25 |
| `dsymutil` | macOS debug symbols | Xcode tools |

Child processes get a built environment, not the caller's: `PATH`, `HOME`, `TMPDIR`, locale and `SDKROOT` pass through; `PG*` variables are removed so that a stray `PGHOST` or `PGDATA` cannot redirect a test run. On Linux with glibc 2.28, Blood cannot start a child in another directory (`docs/releasing.md`, VERIFIED), so the tool passes absolute paths and `make -C`, and never depends on `cwd`. `blood` itself must run at the workspace root; there the tool uses `sh -c 'cd "$1" && shift && exec "$@"'`.

### 4.4 Reading annotated source

[`tool/source`](../../tool/source/) has a lexer of its own with bracket matching. For each file it

1. splits the text into tokens and matches the brackets (`lex.blood`), reading each annotation on the way (`note.blood`);
2. finds what each annotation belongs to, and how far the unit goes that a gate includes or leaves out (`units.blood`);
3. checks names, keys, value types and places against one table of all annotations (`known.blood`);
4. reads the headers of the annotated items into the model of 04 section 3, once for all majors (`model.blood`);
5. writes the file for each major (`file.blood`).

All errors of all files are reported at once, at the author's line and column, with the nearest name for a misspelled one. An annotation or option that is known but has no generator yet is an error that says so (`export.blood`).

**Why not Blood's own parser.** That was the plan, and as a workspace member the compiler can be called: `blood.parse` even accepts most annotations (RAN). But Blood refuses it as a dependency: `blood pkg lock` answers "a fetched package cannot be called 'blood'" (RAN). That leaves a copy of the compiler in our repository, 81 MB, and about 170 MB more of build store for everyone who builds PGOOD (RAN). It would also not be enough, since `blood.parse` refuses gates on statements, on match arms and before `namespace` (RAN), and its functions are internal and may change with any release. Our reader is about 1,150 lines, and the whole tool builds in 6 s.

The risk is that our idea of where a unit ends drifts from Blood's. So we compared them once: in the 4,861 files of Blood's own repository that parse, we blanked 289,380 random units and gave each result to `blood.parse`. It refused 63: heads of closures, types in a `fails` row, branches of `race` and quoted code, where no gate can stand (RAN). The comparison found three errors in our rules first; those forms are now in the generator of the projection tests.

Rejected: `pkg/syntax`, which is a line-oriented highlighter with no spans across lines.

## 5. Postgres installs, images and servers

### 5.1 The registry

```toml
# ~/.pgood/config.toml
[pg.17]
pg_config = "~/.pgood/pg/17/17.11/bin/pg_config"
origin = "built"                    # or "registered"

[pg.18]
pg_config = "/usr/lib/postgresql/18/bin/pg_config"
origin = "registered"
```

The file holds only what a program cannot find out: which `pg_config`, and whether PGOOD may delete the install. Version, flags and paths are asked from `pg_config` at every command, which takes a few milliseconds, so they cannot be out of date.

An install's identity is its version, its preprocessor flags, and the size and time of its `postgres`. It is part of every cache key, so a minor upgrade under a registered path is noticed on the next command. `PGOOD_PG_CONFIG`, a list with colons, replaces the registry for one command, for CI.

### 5.2 Obtaining Postgres

1. Resolve `17` to a minor from `https://www.postgresql.org/versions.json`. pgrx found that feed wrong in the past (`cargo-pgrx/src/command/version.rs`), so an archive that does not exist is an error that names its address. A full version such as `17.11`, or `19rc1`, skips the lookup.
2. Download `postgresql-<v>.tar.gz` and its `.sha256` from `ftp.postgresql.org` with `curl -q --proto =https --tlsv1.2 --fail --location`. `-q` first ignores the user's `.curlrc`, as Blood's own installer does.
3. Verify with `std.crypto.sha256`. PGOOD also carries known hashes for the minors that existed when it was written; a mismatch with those is fatal. A checksum from the same server only detects damage, and the documentation says so.
4. Refuse the archive if any name in it lies outside its own directory. Unpack it with `tar` into `~/.pgood/pg/17/.build`.
5. Configure for the final prefix, `make world-bin`, which includes `contrib`, and install below `.build` with `DESTDIR`. Rename the finished tree into place, and only then register it. A killed build leaves only `.build`, which the next one sweeps.

Default configure flags: `--enable-debug --enable-cassert`, with `CFLAGS="-O1 -g -fno-omit-frame-pointer"` and `CPPFLAGS=-DRANDOMIZE_ALLOCATED_MEMORY`. OpenSSL stays off unless a `--configure-flag` asks for it. Assertions and randomized memory are on because they catch exactly what extension code gets wrong. ICU is used if `pkg-config` finds it, otherwise `--without-icu` on 16 and later, with a notice. Source trees are deleted after a successful build. A build takes about a minute with 10 jobs on an Apple laptop. When it fails, the error shows the end of the log and names missing packages. Since 17 the archives need `bison` and `flex`.

We do not host prebuilt Postgres. It would make us a Postgres distributor for every OS and security release.

### 5.3 Side by side

Every install, image, instance, workspace, store and socket name contains the major, so all five run at once. `pgood start all` starts them in parallel. Commands that take several majors build in parallel up to `-j`, with one exclusive lock per project and major. Output is grouped by major and printed in version order.

### 5.4 Images

pgrx copies the extension into the Postgres install. That breaks when two projects or two runs share an install, when the install belongs to root, and when a test build overwrites the library a developer is using.

Postgres finds its directories relative to its own executable (`make_relative_path` in `src/port/path.c`). An **image** uses that:

```text
image/
  bin/postgres                               copied
  share/...                                  symlinks to the install, one per file
  share/extension/geo.control ...            ours, real files
  lib/postgresql/geo.so                      ours, real files
```

RAN on all five majors: each image took 10 to 12 MB, ran `initdb`, started, loaded an extension present only in the image, loaded `pg_stat_statements` through a symlink, and reported the image's own `PKGLIBDIR`. The original install was unchanged.

Rules:

- `bin` programs must be real copies, because Postgres resolves symlinks to find itself. Client programs run from the install.
- The relative layout of the original is kept. Debian splits `/usr/lib/postgresql/17` and `/usr/share/postgresql/17`; the image reproduces both below one root (TOOLING-P4).
- `share/extension` and the library directory are real directories of links, so adding a file never writes through a link.
- The image key is the install's identity. A stale image is rebuilt at the next start, and the extensions that were added to it move over.
- `lib/bitcode` and `lib/pgxs` are links to whole directories: thousands of files that no extension adds to.
- Each dev instance has its own image (5.5). Each test run has its own too, so a build that finishes during another run cannot change the library under it. To use two extensions together, run both projects with the same `--instance NAME`.
- Installing into an image (`add_to_dev`) writes each file beside its place and renames it. A running backend keeps the old library mapped.

Alternatives: `extension_control_path` with `dynamic_library_path` needs no image and works on 18.6 and 19rc1 when `module_pathname` has no `$libdir/` (RAN), but 15 to 17 lack the first setting. A `DESTDIR` copy of the whole install costs 60 MB. Building one Postgres per project costs minutes.

### 5.5 Dev servers

| Property | Value |
|---|---|
| Instance | One per checkout and major. The id is a hash of the checkout's real path, so two Git worktrees of one extension never share anything. `--instance NAME` picks a named one instead: a second server for one checkout, or one server for several projects. A name has no `-`, so it never meets a checkout's directory. |
| Data directory | `~/.pgood/instances/<name>-<id>/<major>/data` |
| Listen addresses | `localhost`, plus the Unix socket. `tcp = false` under `[servers]` in `config.toml` turns TCP off. |
| Port | Chosen automatically, for TCP and the socket name. See below. |
| Evidence | RAN on all five majors, in shell: two checkouts of one extension built, started, rebuilt and tested at the same time and never saw each other. With one shared install, the second build replaced the first one's code. |
| Socket directory | `~/.pgood/run` if the full path fits 103 bytes, else `/tmp/pgood-<uid>`, mode 0700, owner checked |
| Authentication | `trust`. Over TCP, any program or user on the machine can connect as superuser. `init` and the documentation say so, and recommend `tcp = false` on shared machines. |
| Superuser | the OS user, plus a `postgres` role |
| `fsync` | off, stated in the log and in `status` |

**Choosing a port.** Start from a number derived from the instance id and major, in 20000 to 27999. That is below the ranges Linux and macOS use for outgoing connections, and clear of pgrx's. Skip ports recorded by other instances, then test with a bind, and take the first that is free. Record it in `server.json`, so an instance keeps its port across restarts. The bind test can race with another program, so if Postgres reports the address in use, move on and retry. `localhost` is two addresses, and Postgres starts when it gets only one of them, with a line in its log (RAN). So the bind test covers `127.0.0.1` and `::1`, and the tool treats `could not bind` in the log as a conflict even when the server is up. A lock in `~/.pgood/locks` covers the choice. Still to come: `port` under `[servers]` in `config.toml`, or `--port`, to fix it by hand; then a conflict is an error.

**Finding it.** Nobody should need to know the number. `connect`, `run` and `test` find their own server. `pgood env` prints `PGHOST`, `PGPORT` and `PGDATABASE` for scripts and agents, `pgood get port` prints the number, and `pgood status --all` lists every instance with its checkout, port and state.

**Cleaning up.** A checkout that no longer exists leaves an instance behind. `status --all` marks it, `stop --all` stops it, and `pgood clean --shared` removes it with its data. It also removes bindings and downloads, which are made or fetched again when needed; `--dry-run` only lists. If the directory above the checkout is gone too, the instance stays: that may be a disk that is not there today. A named instance always stays.

Start: take the lock; copy a cached empty cluster if there is no data; write `server.conf`, which includes the cluster's own `postgresql.conf` and is given to Postgres with `config_file`, so `ALTER SYSTEM` still works; start `postgres` detached; hold the lock until Postgres has written its own PID file, or a second start would not see this one (RAN); poll with a real connection, because during crash recovery the server accepts the socket and answers with a FATAL error (RAN). Settings that a server does not start with are not kept.

Stop: check that the PID in `postmaster.pid` is our server: its arguments must name its data directory. Then `SIGINT`. The tool never signals a PID it cannot identify. If a crash left a PID file whose number another program has now, Postgres would refuse to start, so the tool removes the file in that case only.

`run` changes nothing in the user's database except `CREATE EXTENSION IF NOT EXISTS`. When the installed SQL differs from what the database has, it says so and offers `--fresh`; silently dropping an extension would drop the user's tables with it. Libraries listed in `shared_preload_libraries` need a restart, and `run` does that by itself.

`psql` replaces the tool through `exec_replace`, so signals and the terminal behave normally.

### 5.6 `doctor`

One line for each thing that pgood needs, with the command that gets what is missing below it. In order: this release and where it is; its Blood; clang; binutils on Linux; each registered Postgres (runs, is still that major, has server headers, is not for Intel on a Mac); free disk below 2 GB; servers of checkouts that are gone. If all is well, it compiles a small program and runs it, which finds what the list does not think of, such as a processor without AVX2. Exit status 3 if something is missing. The whole takes a second, home is written `~`, and the output is what a bug report should have. `install.sh` ends with it.


## 6. Building

### 6.1 Stages

`run`, `build`, `install` and `test` take one path (`tool/project/src/build.blood`):

1. **bindings**, shared by all projects: `~/.pgood/bindings/<key>/`, made once for each install and version of PGOOD (01, section 9).
2. **plan**, in memory and in milliseconds: read the source, project it for the major, make glue, C, the script and the control file. All mistakes in annotations and SQL objects are found here, before a compiler runs.
3. **assemble**: write the workspace. Files are rewritten only when their bytes change.
4. **blood**, **C**, **link**: the library, with its export list. On macOS the linker refuses a symbol that Postgres does not have; on Linux `nm` compares.
5. Script, control file, and last `built`, which holds the key.

The key covers the bindings, the projected sources, glue, C, export list, script, control file, `package.lock` and the mode. If `built` holds it, nothing runs. A build removes `built` first, so one that is killed at any point is done again. One lock covers building and one covers testing, for each major, so two runs at once are safe and a long test run does not hold up `pgood run`. RAN: 20 runs killed after 20 to 700 ms, each followed by a run that had to show the new code, and 12 runs in fours beside a test run; none went wrong.

| On an M4 Pro, Postgres 18.6, the template | |
|---|---|
| First `pgood run`: bindings, build, cluster, `CREATE EXTENSION` | 12 to 14 s |
| First `pgood run` of another project, bindings there | 6 s |
| `pgood run`, nothing changed | 0.15 s |
| `pgood run`, a function's body changed | 0.6 s |
| `pgood build`, nothing changed | 0.01 s |
| `pgood check`, something changed | 4 s |
| First `pgood test` after a run | 6 s |
| `pgood test`, a function's body changed | 0.7 s |

An added function takes about 4 s, because Blood then looks at the whole workspace again.

**What is checked when.** `build` and `run` compile what SQL can reach, which is what makes them fast. A mistake in a function that nothing calls yet shows up in `check`, which then compiles the test version too: `blood check` accepts some code that `blood build` refuses.

**Keeping data.** `run` compares the script with the one that made the extension. If only the library is new, nothing is dropped: new sessions load it, and tables stay. If the script changed, the extension is dropped and created in one transaction. If objects of the author's depend on it, Postgres refuses, and `run` names them and suggests `--fresh`. The server starts again if `[run] conf` changed, or if it preloads the library and that is new. A setting that leaves `pgood.toml` leaves the server; those given with `pgood restart --conf` stay. Extensions in `[run] create` are created whenever they are missing.

### 6.2 Profiles

| | dev | release | test |
|---|---|---|---|
| `blood build` | `--dev --symbols` | `--release --symbols` | as dev, or release with `-r` |
| Inlining by the linker | no | yes, on Linux if clang finds `lld` | in a release |
| C | `-O1 -g` | `-O2 -g` | as chosen |
| Glue | shipped entries | shipped entries | plus `@pg.test`, `@pg.bench` |
| Fault points | off | not compiled | compiled |
| Symbols | kept | split out | kept |

`--symbols` is needed for line tables: without it the archive had no `.blood` line entries, in dev or release (RAN). It also stores the absolute workspace path; archives without it had none (RAN). A package therefore puts `/NAME///..`, as long as the workspace path, in its place in Blood's archive before linking, splits the line numbers off, and refuses files that name the project, `~/.pgood` or the home directory.

**Inlining by the linker.** Blood compiles each function apart, so without it even a function that reads one address is a call. In a release, `--lto full` leaves LLVM's bitcode in the archive, and the linker makes the code. On Linux only `lld` reads that. It is not required: without it a release is built as before, and one line says that it would be faster with it. The guards around Postgres's functions are C and never bitcode, so nothing is moved across a `sigsetjmp`. RAN, Debian x86-64, Postgres 18, with and without:

| | without | with |
|---|---|---|
| bloodstore, one million small maps: `->`, `@>`, `\|\|` | 342, 334, 845 ms | 247, 241, 635 ms |
| A first release build of bloodstore, of the template | 8.6 s, 7.6 s | 11.7 s, 9.3 s |
| The library of bloodstore, of the template | 543 kB, 270 kB | 410 kB, 186 kB |

The same functions are exported either way, two packages of one source are still identical, and a crash still finds its line. On macOS that needs `-object_path_lto`, because `dsymutil` reads the line numbers from the object that the linker makes.

Tests have a workspace of their own, `test-ws`. With one for both, `run` and `test` in turn would each compile the glue again, and one would wait for the other. It costs about 100 MB for each major.

**Test files in the build.** By default Blood leaves `*_tests.blood` out of a build, so a `@pg.test` function in such a file cannot be called from glue (RAN: `unbound_name`). In the test profile, the generated manifest for the author's package lists explicit `batches` that include those files. The same function then builds into the library, and its `test` blocks still run under `blood test` (RAN). The generated manifest also moves the author's `test_deps` into `deps` for that profile, so test helpers can use `pkg/verify`.

### 6.3 C

Inputs: `pgood.c` (02), generated wrappers (01), generated entry points (04), the author's own C if there is any.

- Include path: `pg_config --includedir-server`, plus `--cppflags`. PGOOD does not reuse `--cflags`: a distribution builds with GCC-only flags or sanitizers that do not apply.
- Wrappers are compiled one object per small group with `-ffunction-sections` and archived in `~/.pgood/cache/shims/<key>`, where the key is header identity, PGOOD release, compiler and profile. The linker takes only what is used.
- `-Werror=implicit-function-declaration -Werror=incompatible-pointer-types -Werror=int-conversion`, so a wrapper that disagrees with the installed headers fails at build time.

### 6.4 Linking

macOS (RAN):

```sh
clang -bundle -bundle_loader <install>/bin/postgres \
  entries.o pgood.o libpgsys_shims.a libgeo.a -o geo.dylib \
  -Wl,-exported_symbols_list,exports.txt -Wl,-dead_strip
dsymutil geo.dylib -o geo.dSYM
```

An unknown Postgres symbol fails here. The final library exported exactly the 13 listed symbols, and none of Blood's runtime (RAN).

Linux (RAN on x86-64, 15 to 19, TOOLING-P1):

```sh
clang -shared -fPIC entries.o pgood.o libpgsys_shims.a libgeo.a -o geo.so \
  -Wl,--version-script=exports.map -Wl,--exclude-libs,ALL -Wl,-Bsymbolic \
  -Wl,--gc-sections -Wl,-z,relro -Wl,-z,now -Wl,--build-id
```

ELF linking accepts undefined symbols, so the tool checks them: every undefined dynamic symbol in `geo.so` must be defined by `postgres` or by a library in `DT_NEEDED`. It reads both with `pkg/binfmt`. An unresolved name is an error that names the object that wants it and, when known, the majors that have the function. This matters for R8: a call to a function that 16 lacks would otherwise fail only when a user runs it.

The **export audit** runs on every link, on both systems: exports must equal the list. Extra or missing names fail the build.

The author's third-party libraries come from `ffi` in `package.blood`. The tool passes those flags to its own link. Static libraries are preferred; a dynamic one is reported by `package` as a dependency.

### 6.5 Diagnostics

Every mistake has the author's file, line and column, the line itself, and a code: `src/geo.blood:12:5: what is wrong [CODE]`. With `--json` it is an event `fault` with `file`, `line`, `column`, `code`, `message`, `more` and `majors`. Codes are Blood's names, numbers of PGOOD's own (04, section 2.5), or an SQLSTATE. `tool/project/src/faults.blood` does this:

- **From Blood.** `blood --json` returns each diagnostic as rendered text, not as fields (RAN), so that text is taken apart. Projection keeps lines and columns, and the excerpt shows the line as the author wrote it.
- **In glue.** Such an error is told only if the author's own code has none, because it usually follows from one. It is told at the function that the glue is for: `` `a` needs `std.sys.Fs`, which functions that Postgres calls do not have ``. If there is no such function it is reported as our bug.
- **From Postgres.** If `CREATE EXTENSION` fails, the server's log says where in the script. A remark above each object names its source, so the mistake is told at that place, and for custom SQL at the very line.
- **Blood's rule in the author's terms.** For a raw call the message says to write `ffi: Ffi {}` or `needs { pgsys.Raw }`. For a value that was not ended it says by what: `a pgapi.Table is ended by pgapi.table_close(move t, lockmode)`. That comes from the generated `pgapi`, which knows what the call returned and what takes it with `move` (`ending.blood`).
- **Several majors.** Equal mistakes are told once, with `(pg15, pg16)` if not all majors have them.

[`tool/testing/live/wrong`](../../tool/testing/live/wrong/) holds wrong programs, each with what must be said about it.

PGOOD's own lints: a direct call to any `pgsys` service outside the permitted packages (00 section 2.1), checked against the generated list of services and not a name pattern; `Spi` in an `immutable` function; code excluded on every configured major; a `test` block that provides a layer over `pgsys`, which cannot run without a server; `std.tasks` in an extension.

## 7. Editors

`pgood lsp` runs `blood lsp` on the generated workspace and sits between it and the editor.

This settles A12: `blood lsp`, started in a three-package generated workspace, took unsaved text through `didChange`, reported `unbound_name` at exactly the right line and column (0.04 to 0.1 s after an edit; about 1 s for the first answer, on a busy machine), and cleared it after the fix (RAN). It offers full-document sync only, UTF-16 positions, hover, definition, document and workspace symbols, and folding. It has no completion, rename or references: `textDocument/completion` answers "method not found" (RAN).

| Message | What the proxy does |
|---|---|
| `didOpen`, `didChange` | Project the whole buffer for the selected major; forward it under the workspace path. Full sync makes this simple. If gates do not balance, publish that error and keep the last good projection. |
| requests | Rewrite the URI, pass the position through |
| results | Rewrite URIs in the author's packages back. Leave `pgood` and `pgsys` paths alone: they are real, read-only files, so go-to-definition into the runtime works. |
| diagnostics | Rewrite; add PGOOD's own; mark code excluded on this major with the `Unnecessary` tag so editors fade it |
| annotation changes | Regenerate items and glue after a short pause, then notify the server |
| completion | Answered by the proxy for `@pg.*` names and arguments only |

The status line shows the major. `pgood.selectMajor` switches it by starting a server for the other workspace; servers for two majors may run at once. Optionally a second major is checked on save, so a developer on 18 sees a 15 error early.

The proxy waits on two streams at once with `std.sys.Poll` (TOOLING-P6). Files outside a PGOOD project pass through untouched. Any editor that can start a language server can use it from the first release. Thin extensions for VS Code, Zed and Neovim come later and only start `pgood lsp`; highlighting reuses Blood's TextMate and tree-sitter grammars, which already have general attribute rules (VERIFIED, `editors/tree-sitter/grammar.js`).

Debug configurations: `pgood run --wait-debugger` prints the backend PID and a ready `lldb -p` or `gdb -p` command.

## 8. Tests

### 8.1 Two kinds

| | Pure | Server |
|---|---|---|
| Written as | `test "name" { ... }` | `@pg.test` on a function |
| Runs in | `blood test` | a real backend |
| Can use | anything except real Postgres; services through fakes | everything |
| Cached | by Blood, when sound | never |
| Gates | `@pg.only` | `@pg.only` |

Most logic should be tested pure. Services make that practical: a function that needs `pgood.Spi` can run with a fake layer.

**Why not run server tests through `blood test`?** We could generate a `test` per server test that opens a connection. Caching would not be the obstacle. Blood classifies each test: one that touches files, processes or sockets has tier `HostEffectful`, and it ran again every time, even with nothing changed, and noticed an edited file; a `Pure` test was served from cache (RAN; the policy is in `compiler/drive/test_run/verdicts.blood`). The obstacles are the rest: the cluster has to outlive individual tests, a backend crash has to be blamed on one test, groups need different server settings, timeouts must cancel the query and not only the client, and reports need server logs. That is a runner, and hiding it inside generated tests makes it worse.

`pgood test` runs both and prints one report. Pure results come from `blood test --json`, which gives name, tier, outcome, output and whether the result was cached (RAN).

Pure tests also run once per selected major, since gates change the code. Blood's cache makes identical cones cheap, but the cache is per store, so the first run of each major pays.

### 8.2 Writing server tests

```blood
@pg.test
pub fn finds_places() needs { pgood.Spi } fails { pgood.Error } {
    pgood.Spi.run("insert into geo_places values ('0,0')")?
    assert places()? == 1
}

@pg.test(error: "invalid geo_point", sqlstate: "22P02")
pub fn rejects_garbage() needs { pgood.Spi } fails { pgood.Error } {
    pgood.Spi.run("select 'abc'::geo_point")?
}
```

The first test inserts and then counts through `Spi.get_i64`. The insert has given the transaction an XID, so the count sees the row (05, section 3).

The runner needs these properties from an annotation. 04 owns the spelling.

| Property | Meaning |
|---|---|
| `error`, `sqlstate`, `detail`, `hint` | The test must fail this way. Text matches as a substring, the state exactly. |
| `skip: "reason"` | Listed as skipped, with the reason |
| `conf: "k=v, ..."` | Needs server settings; tests with equal settings share a server |
| `isolated` | No surrounding transaction, and a server of its own, made from the cached empty cluster in about 0.3 s: for a commit, a background worker, `NOTIFY`, DDL that cannot run in a transaction, and more sessions (8.6). A server, not only a database, because workers and settings belong to the server |
| `serial` | Runs alone |
| `upgrade_from: "1.0"` | Create the extension at that version, run the test's `before` SQL, update, then run the test. **Not built** |
| `timeout: N` | Seconds |
| `leaks: "reason"` | Skip the leak check, and say why |

**Tests use plain `assert`.** A failure traps, the entry point turns the trap into an `ERROR` with the file and line, the transaction rolls back, and only that test fails. The trap skips `defer` and leaks a little, which does not matter in a throwaway server. The runner skips the leak checks of 8.4 for a test that already failed. There is no `pgood.check`.

**A failed comparison shows both sides.** Outside Blood's own tests, a failed `assert` reports only its position. So `pgood test` compiles `assert a == b` in a test as `assert pgood.testing.eq(a, b)`, in its own copy of the source: the function compares, and keeps both values as text for the report of the trap, which gives them as DETAIL ([`compare.blood`](../../tool/source/src/compare.blood), [`compared.blood`](../../runtime/testing/compared.blood)). The signature of the test gets the service for it there. This covers `==`, `!=`, `<`, `<=`, `>` and `>=` at the top of an assert or of a part that `&&` joins, in functions with `@pg.test` only. If Blood refuses such an assert, because its type has no `Show` or because it is wrong, that assert is compiled as its author wrote it, so mistakes keep their columns.

Glue must not provide Blood's `std.test.Asserts` instead: in a static library, a failed check in a body that `needs` that service ignores the layer we provide, prints the values to standard error and calls `_exit(1)`, which ends the backend (RAN). So a `@pg.test` function whose row has `std.test.Asserts` is an error at projection.

**`pgood.testing.Server`** runs SQL as a user of the extension does: `run` for what it does, `value` for one value, `rows` for all of them, `error` for the error that it ends with, and `plan` for what `EXPLAIN (COSTS OFF)` prints. Values are text.

### 8.3 What is installed

The test build has the shipped entry points plus one wrapper per test. The extension SQL is byte for byte the SQL that ships. After `CREATE EXTENSION geo`, the runner executes `geo_tests.sql`, which creates a schema `pgood_tests` and the test functions as plain functions outside the extension.

pgrx builds test functions into the extension SQL behind a feature, so what is tested differs from what ships. Here only the library differs, by extra exports. `pgood test --release --shipped` closes that gap too: it runs regression tests against the exact files `pgood package` produces.

### 8.4 A run

1. Build the test profile for each selected major. Create this run's test image.
2. Clone a template data directory. The template is made once per image by `initdb` (1.3 s with assertions, RAN), then copied with a file clone where the filesystem supports it.
3. Start one server per distinct `conf` group, one group at a time, so memory use stays bounded. Default settings: `fsync=off`, `full_page_writes=off`, `max_connections` from `-j`, `log_min_messages=info`, `BLOOD_RT_SCRUB=1` in the server's environment (02 section 10.1), `log_line_prefix` with PID and application name, `restart_after_crash=on`, `max_stack_depth` at its default.
4. In `template1`-derived database `pgood_test`: create required extensions, the extension, then the test functions.
5. Run tests over `-j` sessions. For each: set `application_name` to the test name; record invariants; `BEGIN`; `SELECT pgood_tests."name"()`; compare the outcome; `ROLLBACK`; check invariants again.
6. Stop the server and check that it shut down cleanly. A failed assertion or leak warning at shutdown is a failure of the run.
7. On success, delete the cluster. On failure keep the last one and print its path and a `pgood connect --run` command.

A prototype of this runner in Blood started a detached postmaster, connected over its socket, passed and failed tests by SQLSTATE, and told an ordinary failure from a killed backend (RAN).

**State.** The cluster is new for every run and every test rolls back, so no result depends on an earlier run. What a rollback does not undo is documented: sequences, `isolated` tests, shared memory, and `dblink`-style side channels.

**Order.** Tests run in a shuffled order with a printed seed. `--seed N` repeats it. A test that passes only in one order is broken, and this shows it early.

**Crashes.** When a backend dies, Postgres restarts all sessions. The runner marks the test whose session got the unexpected EOF as `CRASHED`, treats other running tests as not run, waits for recovery and reruns them one at a time. If two sessions broke together, each suspect is rerun alone to find the culprit. It attaches the log lines for that PID and, if a core or macOS crash report exists for it, a symbolized trace.

**Timeouts.** At the limit, cancel through a second connection. After 5 s, terminate the backend. After 10 s more, kill the server, and report where the backend was stuck if a debugger is available. A backend that ignores a cancel usually lacks a `CHECK_FOR_INTERRUPTS`, and the message says so.

**Invariants checked around each test**, through a support package that is part of the test library:

- `CurrentMemoryContext`, `CurrentResourceOwner`, the transaction nest level and the interrupt holdoff counts are what they were.
- `pgood_call` is null and no PGOOD error context remains.
- `TopMemoryContext` and its children have not grown by more than a threshold after a warm-up call.
- Assertion builds: no pin, lock, relcache or snapshot leak warning in this backend's log. The runner fails the test on `WARNING` lines that match Postgres's leak messages.
- Blood traps counted during the test equal the traps it expected.

### 8.5 Reports

```text
pg17  geo 1.0.0  dev  assert  seed 88213
  pure     41 passed (38 cached)
  server   27 passed, 1 failed, 1 skipped   1.9 s

FAILED  pg17  geo.finds_places   src/geo.blood:141
  assertion failed: assert places()? == 1
  sqlstate  XX000
  log       .pgood/pg17/test/last/server.log:212
  rerun     pgood test pg17 finds_places --seed 88213
```

`--json` gives events; `--junit FILE` writes the common CI format.

### 8.6 Several sessions

Locking, visibility, invalidation and background workers need more than one connection. In an `isolated` test, `pgood.testing.session()` opens one, over the server's socket, from the test's own backend. It speaks the protocol itself ([`sessions.blood`](../../runtime/pgood/sessions.blood)), because `libpq` must not be loaded into a backend. `start` and `finish` run a statement that blocks, `until` waits for a condition, and `notifications` and `notices` give what the server sent. Before each step the test commits what it did, so it holds no snapshot and no lock that the author does not see.

### 8.7 What exists

[`tool/cli`](../../tool/cli/) runs the tests of the runtime ([`runtime/tests`](../../runtime/tests/)): 38 in a server and four pure, on five majors, dev and release (RAN, macOS arm64 and Linux x86-64). It has `[SEL...] [FILTER...]`, `--list`, `-j`, `-x`, `--seed`, `--timeout`, `--release` and `--keep`, plus `--pg-config` and `-C`. [`tool/testing/live`](../../tool/testing/live/) runs it on a project made to fail: a trap, a wrong SQLSTATE, an error that did not come, interrupts left held, two crashes, a hang, a hang that ignores its cancel, and a server that does not start, each reported for the right test (RAN on both).

| | Time on an M4 Pro, Postgres 18.6 |
|---|---|
| First run: bindings, wrappers, build, cluster | 12 s |
| Nothing changed | 3.7 s, of which 1.1 s in two servers |
| One test edited, and only its file's tests run | 1.4 s |
| Five majors, nothing changed | 12 s |
| [`tool/testing/live`](../../tool/testing/live/) | 9 s, mostly waiting for the hangs |

It differs from this section so far:

- **Glue covers every annotation that makes an SQL object** (04, section 2.2), and `@pg.test`, `@pg.init`, callbacks and hooks. What `tool/source` reads and nothing builds yet is an error that says so: settings, workers, shared memory. `WORKS` in `tool/source/src/export.blood` is the list.
- **Gates work in all positions of 00 section 6.3.** A report counts the tests that a major does not have, as in `2 passed, 2 not for pg16`. The gate counts before `conf`, so a setting that only 18 knows starts no server on 17. [`tool/testing/live/gated`](../../tool/testing/live/gated/) has a project with every kind of gate.
- **`@pg.test` cannot be in a `*_tests.blood` file**, because Blood leaves those out of a library. That is an error with its line.
- **Settings.** Tests with equal `conf` share a server, and the servers run one after the other. The library is found by its name, so `conf: "shared_preload_libraries=NAME"` preloads it. Tests whose server does not start are reported as not run.
- **Dependencies.** The project's `package.lock` names the Blood packages that it uses. The runner writes the file if there is none.
- **Installs come from `--pg-config`, `PGOOD_PG_CONFIG` or `pgood init`.** Tests run in an image of the install with the extension in it.
- **A crash ends every session of the server.** Postgres tells the others that it was not them, so such a test is never blamed: it runs again alone, once the server is back, and again if it is told so then. That includes a session that ends during the checks after its test.
- **The runner's own checks after a test** are `pgood_call`, the transaction level, the interrupt counts and saved errors. Memory growth and Postgres's leak warnings are not checked.
- A cancel is the session's `statement_timeout`. After as long again, but at most 5 s, the backend gets `SIGQUIT`, which restarts the server's other sessions; their tests run again.
- The keys of `pgood.toml` that work are all of `[extension]` that a control file has, `[postgres] versions` and `default`, `[run] database`, `create` and `conf`, and `[test] timeout` and `jobs`. Others are refused, with a suggestion.
- No `--json`, `--junit`, `serial` or `skip`.

**Faults.** A test can make the runtime fail at three points, saving an error, reporting a trap and reporting a callback's error as a `WARNING`, with `pgood.inject`. Shipped code has [a function that returns false](../../runtime/pgood/fault.blood) there; a test build replaces that file. Section 10 describes the general form.

## 9. Other suites

### 9.1 SQL regression

Layout: `tests/regress/sql/*.sql`, `expected/*.out`, and `setup.sql`. Behavior follows Postgres and pgrx.

- Expected output for a major is the first of `name.pg17.out`, `name.out`. A range form, `name.pg15-16.out`, is allowed. Overlapping files are an error.
- Runs from the test image against a fresh database for each run; `--keep-db` keeps it. Files in `tests/regress/schedule` run in the given groups; otherwise they run one after another in name order.
- Output comes from `psql -X -a -q`. Comparison is exact, with `pkg/diff` for display. Normalizing rules live in `tests/regress/normalize.toml` and are applied to both sides.
- `--add NAME` runs a new file and writes its expected output. `--accept` replaces expected output for failing files that match the filter, and shows the diff first. In CI (`CI=true`) both are refused.
- When output differs between majors on `--accept --all`, the tool writes the smallest set of version files and removes redundant ones.

### 9.2 Upgrades

`pgood test` proves that an upgraded extension equals a new one (04 section 11.4), from each version in `sql/released/`, on every selected major, unless a name filter was given. It uses a server of its own with the image of the tests, says `upgrade  1 passed, from 1.0`, and exits with 1 on a difference, or on a line in a script that waits for the author. `pgood upgrade` writes the scripts (04 section 11.5); its own tests are pairs of versions with one of every change (`tool/testing/live/upgrades`). Migrated data is not tested: `@pg.test(upgrade_from: "1.0")` is **not built**. `pg_upgrade` is not tested; it is Postgres's business (REQUIREMENTS).

### 9.3 Property tests

Pure: `pkg/verify` inside `test`.

In the server: `verify.check` works from a static library, including a body that calls a service of the enclosing function; 200 trials ran through an exported function (RAN). A planted bug was found, shrunk to the smallest failing input and given a replay token (RAN). `verify.property` needs `std.test.Asserts`, which would end the backend on a failure (8.2), so glue does not use it. PGOOD wraps `verify.check`:

```blood
@pg.test
pub fn text_round_trips() needs { pgood.Mem } fails { pgood.Error } {
    pgood.testing.property(trials: 500) { mut t => round_trip(t.draw<Label>())? }?
}
```

(Illustrative; 02 and 03 fix the types.) Each trial runs in a subtransaction, so that what a failed trial left behind is undone before the runner recovers from its error (02 section 5). On failure the report has the shrunk value and a replay token.

Required properties for PGOOD itself: every type in 03 round-trips in both directions, inline, short, compressed and external; binary and text I/O agree; Blood results equal the built-in SQL function for the same operation; the projection properties in 00 section 10.

### 9.4 Sanitizers and Valgrind

| Tool | Where | How | Status |
|---|---|---|---|
| ASan | macOS | `blood build --asan`, C and link with `-fsanitize=address`, run `postgres` directly with the runtime in `DYLD_INSERT_LIBRARIES` | RAN: the whole A1 script passed under it, 2,000 traps and 20,000 caught errors included. It reports planted overflows in raw Blood code, in a C wrapper and in Blood's heap (RAN, TOOLING-P2). |
| ASan | Linux | same, `LD_PRELOAD` | RAN on x86-64: the same three reports |
| UBSan | both | `blood build --ubsan` is accepted (RAN) and the C parts are instrumented | Blood already traps on overflow and bounds |
| Valgrind | Linux | Postgres built with `USE_VALGRIND`; Postgres's own suppressions plus ours | RAN on x86-64 with ordinary servers: correct calls are clean, planted overflows are reported. A `USE_VALGRIND` server, needed to see inside memory contexts, has not run (TOOLING-P3) |
| `CLOBBER_CACHE_ALWAYS` | Linux | `debug_discard_caches=1` | A setting on assertion builds of 15 to 19; needs no rebuild |

`pg_ctl` starts the server through a shell, and macOS removes `DYLD_*` variables from system programs, so sanitizer runs start `postgres` directly. ASan does not see inside a memory context, because `palloc` carves up larger blocks. Valgrind does, through Postgres's annotations. Randomized freed memory in our default Postgres build covers part of the gap on macOS. Three rules follow from TOOLING-P2 (RAN on macOS):

- Set `BLOOD_RT_NOCACHE=1`. Without it, Blood's own allocator hands out small blocks from slabs, and ASan does not see an overflow between them. A write into the unused end of a block still goes unseen.
- Use the dev profile. Release builds inline, and the report then names the line of the call in the exported function, not the line of the bug.
- Load the runtime before the library. A server without the runtime dies as soon as it loads an instrumented library, `create function` included, so a sanitizer build goes only into its own image.

Leak detection is off: Postgres frees contexts, not chunks, and Blood traps leak by design.

If Valgrind rejects an instruction, build with `BLOOD_CPU=generic`; its effect on x86-64 is in TOOLING-P5.

## 10. Fault injection

The guards are the most important code in PGOOD and the least exercised by ordinary tests: most guarded calls never fail. So the test build can make them fail.

With `PGOOD_FAULTS`, bindgen emits one more line in every guarded wrapper, inside `PG_TRY`. It is part of the test build only:

```c
#define PGOOD_FAULT_POINT(id)  do { if (unlikely(pgood_fault_armed)) pgood_fault_hit(id); } while (0)
```

`pgood_fault_hit` is C, because it raises from inside the guard. It is test support and is never linked into an extension.

A settable point has a mode: `error` raises SQLSTATE `PGF01` before the call; `error_after` raises it after the call has succeeded, so its result is lost; `palloc` fails the Nth allocation inside the call (02, RUNTIME-W15); `cancel` sets the interrupt flags; `trap` makes the next Blood entry trap. In `error_after`, whatever the real call acquired must be released by the abort.

**The sweep** (`pgood test --faults`): run a test once and count the guarded calls it makes, K. Then run it K times more, failing call 1, 2, ... K. SQLite tests memory failure this way. Every run must end in one of two ways: the test raises `PGF01`, or it recovered from the error by name and passed. All invariants of 8.4 must hold, and the same backend must then answer a query. Tests with more than 500 calls are sampled with a seed.

This finds: a `catch` that swallows an error, an entry point that drops the error, a resource held across a call without `defer`, a context left switched, and rollback mistakes. Extension authors get it for their own code with no extra work.

Two more negative tools:

- **Nothrow audit.** In test builds each nothrow wrapper replaces `PG_exception_stack` with a handler that reports the function and aborts. A wrong entry in 01's list becomes a named failure.
- **Controls.** The suite contains deliberately broken variants: a skipped release, an unguarded call, a waiting error that is dropped. Each must be caught. A checker that has never failed proves nothing.

## 11. Benchmarks

`@pg.bench` functions run in a backend, in release mode, on a Postgres without assertions. If the configured install has assertions the command says so and asks for `--dev` or another install; numbers from an assertion build mislead.

```blood
@pg.bench
pub fn bench_label(cx: pgood.Context, mut b: pgood.testing.Bench) needs { pgood.Mem } fails { pgood.Error } {
    while b.next() { pgood.testing.keep(label(cx, name)?) }
}
```

(Illustrative.) The loop is in Blood, because a closure cannot cross into C. Warm-up, sampling and statistics follow pgrx-bench, with estimates from Blood's `std.perf.stats`, which `apps/bbench` uses. Results go to a schema in the benchmark database and to `.pgood/bench/*.json`, with Postgres version, settings, CPU, Blood version and commit. `--compare` refuses to call a difference significant when those differ.

PGOOD tracks its own costs as a suite: an empty function, one guarded call, one nothrow call, text in and out by size, SPI, a set-returning function of a million rows. Each is compared with the same function in C, built in the same run. They are measured by hand, on a quiet machine.

## 12. Shipping

### 12.1 `install`

Release build, then files go to the directories `pg_config` names, each written beside its target and renamed. `--sudo` runs only the final copy as root, never the build. Order: library, scripts, control file, so `CREATE EXTENSION` never sees a control file without its parts. An `installed.json` in `~/.pgood` records hashes, and `install --remove` deletes only files that still match.

### 12.2 `package`

`pgood package` makes `dist/geo-1.0.0-pg18-linux-x86_64.tar.gz`, and beside it `..-debug.tar.gz` with the line numbers. The first is for someone who has Postgres and nothing of ours:

```text
geo-1.0.0-pg18-linux-x86_64/
  install.sh                  copies the files where pg_config says; without one, finds Debian's, PGDG's and Red Hat's places.
                              --remove takes them away again
  lib/geo.so  share/extension/geo.control geo--1.0.0.sql
  manifest.json               versions of Postgres, PGOOD and Blood, processor, oldest glibc, other libraries, SHA-256 of each file
  licenses/                   PGOOD's, Blood's, those of packages in package.lock, and the project's own
  README.md
```

It is built for one install, with that one's headers: `--pg-config`, or the registered one of that major. A library made with the headers of a Postgres with assertions would not fit anybody else's server. If pgood built that Postgres, it builds the same version without them once, in `pg/18/18.7-plain`, and uses that; any other is refused. For Linux that means building on the distribution, or an older one, in a container.

A package is built from an empty workspace, always for any processor of its kind, and with fixed times and owners, so two builds are identical (RAN: Mac, and Debian, Ubuntu and AlmaLinux with the Postgres of apt.postgresql.org and yum.postgresql.org). Functions keep their names in the library, so a crash report says something without the debug archive.

**Licenses.** Blood's runtime is linked into every extension, and Blood is MIT, so its notice and those of what it contains go along. A project without a LICENSE file gets a remark.

**Left out.** `deb`, `rpm` and PGXN are TOOLING-18b. A tree of absolute paths, because `install.sh` works for every layout. `--cpu`, because code for newer processors needs a check at load and nobody has asked. Headers of the oldest minor: Postgres keeps its ABI within a major, and pgxs extensions are built the same way.

### 12.3 Portability

- **CPU.** Blood compiles for `x86-64-v3` by default (`docs/blood-defaults.md`, VERIFIED). A library built that way kills the backend with an illegal instruction on older machines, and the postmaster then restarts everyone. `pgood package` always passes `BLOOD_CPU=generic`. Blood's precompiled std honors `generic`: a cross-built x86-64 archive had no AVX or BMI instruction, against more than a thousand by default (RAN, TOOLING-P5).
- **glibc.** Programs link against the build machine's libc. A package says in its manifest and on the terminal which glibc it needs. The PGOOD archive is built on AlmaLinux 9 and needs 2.34: Debian 12, Ubuntu 22.04, RHEL 9 and later. musl, so Alpine, is unsupported.
- **Postgres minors.** A library built against 17.4 loads in 17.11, as for any C extension.
- **macOS.** arm64 only, since Blood has no Intel macOS toolchain. Libraries get an ad hoc signature from the linker. Notarizing is the distributor's step.

### 12.4 Shipping PGOOD

One archive for each host, macOS arm64, Linux x86-64 and arm64, about 120 MB: `bin/pgood`, `blood/` with its compiled standard library, `runtime/`, `rules/`, `templates/` and `licenses/`. Bindings are not in it, since they come from the headers of each Postgres (R15). Blood is, because the build we need is in no release of Blood, and an old extension must still build when one disappears; so there is no mirror and `init` fetches nothing but Postgres.

[`tool/release`](../../tool/release/) has it all: `archive.sh` makes the archive, `linux` does so in AlmaLinux 9, `install.sh` is what people run, and `try` uses an archive as they will, in bare containers with only the documented packages: install, build a Postgres, `new`, `run`, `test`, `package`, and then installs that package in a second container that has only Postgres. A person runs these on their own machines, one for each host, and publishes the result; nothing runs on GitHub.

`install.sh` checks the archive's SHA-256, writes to `~/.pgood/releases` and makes one link, `~/.local/bin/pgood`. The sum comes from the same place as the archive, so it finds damage, not a forged release; signing is worth doing before 1.0.

The tool sends no telemetry and checks for updates only when asked.

## 13. Projects and documentation

### 13.1 Templates

`pgood new geo` writes `package.blood`, `pgood.toml`, `src/geo.blood` with two functions, one ordinary test and one server test, `AGENTS.md`, which tells an agent how to work on the project, `README.md` and `.gitignore`. The template is a project itself, [`templates/basic`](../../templates/basic/), and `tool/linux/run` tests it like any other. The other templates are to come.

| Template | Shows |
|---|---|
| `basic` | functions, errors, tests |
| `type` | a varlena type with operators and an index |
| `bgworker` | a worker, settings, preload |
| `raw` | `pgsys` calls, contexts, `ffi: Ffi {}` |
| `library` | a shared PGOOD library |

### 13.2 Examples

Each is a complete extension with tests on all majors, and each exists to prove a requirement: `geo` (the 00 example), `labels` (zero-copy varlena, TOAST slices: R6), `contexts` (R5), `rawscan` (direct table access: R4), `versions` (one feature with three implementations by major: R8), `counter` (shared memory and a worker), `audit` (triggers and hooks), `errors` (every direction of R3), and `clib` (a third-party C library).

### 13.3 Documentation

Tutorial, guide by task, reference and a "for pgrx users" page. Every Blood block in the docs is extracted and compiled by our tests for the default major. The annotation reference is generated from the same table the tool uses, so it cannot be out of date. `pgood explain CODE` prints the long form of any PGOOD diagnostic. An `AGENTS.md` in each template tells coding agents the inner loop and the rules in 00 section 3.6.

## 14. Where the tests run

**Nothing runs on GitHub.** Tests run on machines of our own, by hand:

| What | When | Where |
|---|---|---|
| `blood test` in `tool/`, `pgood test all` in the runtime, the bindings and the examples | every change that touches them | macOS arm64, majors 15 to 19 |
| `tool/linux/run`: the same in a container, with Postgres from its Debian packages | before a change to linking, builds or bindings counts as done | Linux x86-64; arm64 now and then |
| `tool/testing/live` | a change to the test runner, or to upgrades | macOS, and Linux with `PGOOD_LIVE=1`. One build can take 2 GB and ten run at once, so a machine with 12 GB is too small for them together |
| Faults, Valgrind, ASan, `debug_discard_caches=1`, long leak runs | before a release | Linux x86-64 |
| A clean machine: install, `init`, `new`, `test`, `package`, offline rebuild | before a release | a fresh container |
| Everything, with the new version | a new Blood (00 section 8), a new Postgres minor or major | both |

A support change follows Postgres: a major is added at its first beta as experimental and removed in the first PGOOD release after its end of life.

`pgood new` writes no workflow. An author who wants one needs a single line in it, `pgood test all`.

## 15. Debugging

- `pgood run --wait-debugger` and `pgood test NAME --debug` print the PID and pause before the first call.
- **Symbols.** The final library's `.dSYM` has Blood line tables, and `atos` turned an address inside `ext.child_sum` into `ext.blood:6` (RAN). Paths in the debug data point to projected files, which have the author's lines and columns. The tool writes `settings set target.source-map` for lldb and `set substitute-path` for gdb so that the editor opens the author's file.
- Blood symbols look like `blood$ext_ext.child_sum_<hash>`. `pgood symbolize` filters any text or stack trace and prints `ext.child_sum`; perf and samply output can be piped through it.
- A trap message already has the function, file and line (P1).
- Later, a command prints the open calls into Blood, traps so far and memory contexts of a live backend, through a debug function in dev builds.
- After a crash: `ulimit -c unlimited` before `pgood start` on Linux, and the crash reporter's file on macOS.

## 16. Probes

Settled on macOS arm64 with Blood 0.0.19. The programs are deleted; [the last commit that had them](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/tooling) keeps them. R1, R2, R5, R8, R9 and R10 use Blood's source, `BLOOD_SRC`, at the version under test.

| ID | Question | Result |
|---|---|---|
| TOOLING-R1 | Can the CLI be a Blood program: derive, TOML edit, gzip and tar, process, exec? | RAN: yes |
| TOOLING-R2 | Can `pkg/pg` use a Unix socket? | RAN: yes, by handing it the descriptor |
| TOOLING-R3 | Does `blood test` cache tests that depend on outside state? | RAN: no. Only the `Pure` test was cached. |
| TOOLING-R4 | Does `blood lsp` serve unsaved text in a generated workspace (A12)? | RAN: yes, at exact positions |
| TOOLING-R5 | Can Blood's parser be linked and read `@pg.*`? | RAN: yes, except gates on statements, arms and `namespace` |
| TOOLING-R6 | Can a relocated image replace writing to the install? | RAN: yes, all five majors |
| TOOLING-R7 | Do static libraries carry line tables to the final library? | RAN: yes, with `--symbols` |
| TOOLING-R8 | Can a Blood program start, use, crash and stop a server? | RAN: yes |
| TOOLING-R9 | Can `*_tests.blood` files be part of a library build? | RAN: only with explicit `batches` |
| TOOLING-R10 | Does property testing work inside a static library? | RAN: `verify.check` yes; with `verify.property`, a failure would end the backend |
| TOOLING-R11 | Does an extension load from outside the install on 18? | RAN: yes, on 18.6 and 19rc1 with `extension_control_path` and `dynamic_library_path` |
| TOOLING-P2 | Does ASan report a planted overflow in raw Blood code, in a C wrapper and in Blood's heap? | RAN on macOS, all majors: yes, with the rules in 9.4. The same on Linux x86-64. |
| TOOLING-P5 | Does `BLOOD_CPU=generic` remove AVX2 from a static library, std included? | RAN, by disassembling a cross-built x86-64 Linux archive: yes. Not yet run on a baseline CPU. |
| TOOLING-P1 | Does the Linux link in 6.4 hide Blood's runtime, and does the undefined-symbol check find a missing function? | RAN on x86-64, 15 to 19: yes to both. |
| TOOLING-P8 | Do projects that build at once corrupt Blood's shared cache? | RAN: no. 24 builds, 12 of them killed and repeated, gave one identical archive. |

Open. P1, P3 and P4 have probes that run only on Linux (`linux-link`, `valgrind`, and `image` on Debian packages); P2 runs there too. None has run there yet.

| ID | Question | Smallest program | Expected | Fallback |
|---|---|---|---|---|
| TOOLING-P3 | Does Blood code run clean in a server built with `USE_VALGRIND`? | `tooling/valgrind` on such a build | no errors outside suppressions; a palloc overflow is seen | ASan for the C parts |
| TOOLING-P4 | Do images work with RHEL packages? (Debian: RAN, yes.) | An image in a container; `CREATE EXTENSION` | works | copy the install |
| TOOLING-P5 | Does the `generic` library run on a baseline CPU? | Run it under an emulated baseline CPU | works | require v3 and check in `_PG_init`. `BLOOD_STD_STORE=0` is no fallback: an installed Blood then has no std at all (RAN). |
| TOOLING-P6 | Can one Blood process relay two streams without deadlock on large messages? | Proxy a recorded LSP session with a 5 MB document | identical transcript | two relay threads in the tool |
| TOOLING-P7 | Does the pinned toolchain work from `~/.pgood` with `HOME` unwritable and an unrelated `blood` on `PATH`? | A build with both conditions | builds; nothing written elsewhere | set `HOME` for the child |
| TOOLING-P9 | How large are a store and a cold build with full bindings for one major? F8 answers it for `pgapi` alone: 127 MB. | 01's first complete `pgsys` with all structs and wrappers | under 300 MB, under 30 s | split `pgsys` by header group; assemble only what is used |

## 17. Interfaces and bootstrap

### 17.1 What this spec needs from others

| From | Need |
|---|---|
| 01 | A generator the tool calls per install, writing to `~/.pgood/bindings/<fingerprint>/`; wrappers grouped by object with a table of Blood name, C symbol, class (guarded, nothrow, batched) and majors; a compile-time layout check against installed headers; the oldest minor each set supports |
| 01 | `PGOOD_FAULT_POINT` and the nothrow handler in wrappers of a test build |
| 02 | The trap count and the depth of `pgood_call` as readable values; the source position in `pgood.Error` |
| 03 | Generators and equality for each type, for property tests |
| 04 | `items.json` with spans in the author's file; test and bench entries with the properties in 8.2; `geo_tests.sql` separate from the extension SQL; the glue-to-author span table; the export list; a schema step that runs without a server |
| 05 | Test helpers for workers, hooks and triggers; which features need preload |

This spec gives them: `tool/source` for lexing, projection and items; the `Tools` service; image and cluster functions; the server test runner and the fault sweep.

### 17.2 Bootstrap order

[PLAN.md](PLAN.md) turns this order into milestones; B0 to B3 are its M1, B4 is M2, B5 and B6 are M3.

PGOOD's tests need PGOOD's tool, which needs PGOOD's libraries. The cycle is broken by building the lower half with plain `blood`, `clang` and a script.

| Stage | Exists | Tested by |
|---|---|---|
| B0 | the probes and a POSIX shell runner, deleted since | itself |
| B1 | `tool/source`, `tool/postgres`, `tool/link` as plain Blood packages | `blood test`; no PGOOD needed |
| B2 | `pgood pg install`, `start`, `stop`; images | integration tests written in Blood with `pkg/pg` |
| B3 | `pgood.c`, the prototype generator's wrappers and entry points, hand-written glue | boundary suite from B0, run by B2 |
| B4 | rule loader, bindgen output for one major, then five | layout checks; the B3 suite again over its output |
| B5 | projection, item model, glue generator; `check`, `build`, `run` | the `geo` example compared with B3's hand-written glue |
| B6 | server test runner, `pgood_tests` schema | **PGOOD tests itself from here**: `runtime/pgood` becomes a PGOOD project with `@pg.test` functions |
| B7 | faults, regress, upgrade, package, bench, lsp | self-hosted suites and the examples |

The B0 runner and the B3 suite stay forever. If the server test runner breaks, something that does not depend on it must say so. The runner's own tests feed it extensions that crash, hang, leak, trap and fail, and check what it reports.

The tool is always built with plain `blood build`, never with `pgood`.

## 18. Conflicts with the architecture, settled

00 adopted items 1 to 4, 6 and 7. The evidence stays here.

1. **Install target (00 section 6.4, step 8).** 00 installs into the major's own `pkglibdir` and `sharedir`. This spec installs development and test builds into an image, and writes to the real install only on `pgood install`. Evidence: TOOLING-R6.
2. **Non-ASCII text in an inline annotation (00 section 6.3, rules 2 and 3).** "Same length" is ambiguous. `é` is two bytes but one UTF-16 unit, `blood lsp` counts UTF-16 units, and spaces cannot match both. An annotation on its own line has nothing after it, so it is safe. For an annotation or gated unit with code after it on the same line, PGOOD refuses non-ASCII text and suggests moving it to its own line.
3. **Order inside projection (00 section 6.3).** Gates must be resolved on tokens before parsing, because Blood's parser refuses attributes on statements, match arms and `namespace` (TOOLING-R5). The author syntax in 00 is unaffected.
4. **Generated manifests need explicit `batches` in the test profile**, or `@pg.test` functions in `*_tests.blood` files do not exist in the build (TOOLING-R9).
5. **Two sibling specs.** 04 planned its own header parser. Blood's can be linked and reads the annotations (TOOLING-R5), so 04 uses `tool/source`. 02's `malloc` interposition is deferred.
6. **A12 is closed**, with a limit: Blood's server has no completion, so neither do we beyond annotations.
7. **CPU baseline.** 00 does not mention that Blood targets AVX2 by default. It is now in 00's list of risks.

## 19. Risks

| Risk | Response |
|---|---|
| Blood's syntax changes under `tool/source` | It reads tokens, brackets and item headers only; Blood itself checks what it writes; version pin; repeat the comparison in 4.4 at each new pin |
| Images depend on Postgres relocation rules | Tested on every major and distribution layout; fallback is a full copy |
| Blood caches grow without bound | Prune per store; `status` shows disk use |
| Build time with full bindings is only partly measured (F8) | TOOLING-P9 before B5; split `pgsys` if needed |
| Building the tool needs Blood's repository, not only its release | Pin the tag; the finished tool is a binary, so extension authors do not need it |
| Several PGOOD releases fill the disk | 220 MB each, in directories with their version as the name |
| Fault sweep is slow | Sampling, parallel sessions, nightly job |
| macOS and Linux link models differ | Export audit and symbol check on both; no release from one platform only |
| `curl` or a toolchain is missing on a user's machine | `install.sh` ends with `doctor`; each command names what it misses |

## 20. Work items

| ID | Work | Depends on | Accepted when |
|---|---|---|---|
| TOOLING-1 | Move R1 to R11 into `probes/` | AR-1 | one runner reproduces each result |
| TOOLING-2 | Close P1 to P5 on Linux | AR-2 | results recorded, fallbacks adopted where needed |
| TOOLING-3 | `tool/postgres`: registry, download, build | none | `pg install` works for five majors on three hosts; a killed build leaves nothing registered; a changed byte in the archive is refused |
| TOOLING-4 | Images, instances and clusters | TOOLING-3 | five servers run at once; two worktrees of one extension run, test and rebuild at the same time and share no port, socket, data directory or library; a hash of the original install is unchanged after a full test run; stale PID files are handled |
| TOOLING-5 | `tool/source`: lexer pass, gates, projection, item reader (replaces AR-5). **Done**, for the edges see 8.7 | none | properties in 00 section 10 hold on the corpus, including gates in every position |
| TOOLING-6 | Project model: `pgood.toml`, plan, stages, locks, workspace assembly (replaces AR-7) **Done** (6.1) | TOOLING-5 | an unchanged build runs no compiler; every stage survives a kill at any point |
| TOOLING-7 | C compile, link, export audit, symbol check (replaces AR-8) **Done** | AR-2 | an extra export and a missing function each fail the build with the name |
| TOOLING-8 | CLI, version pin check, output, exit codes, completions **Done** for the commands there are | TOOLING-6 | a pin mismatch names the fix; every command has `--json` tests |
| TOOLING-8b | Launcher, after 1.0 | TOOLING-8, TOOLING-22 | two projects pinned to two releases work from one `pgood` |
| TOOLING-9 | `check`, `build`, `run`, `connect`, `expand`, `install` **Done**, `--sudo` not tried | TOOLING-4, TOOLING-7, TOOLING-8, CODEGEN-W5, CODEGEN-W6 | the `geo` example goes from `new` to a query with five commands on a clean machine |
| TOOLING-10 | Diagnostic mapping **Done** (6.5): 59 wrong programs with 121 mistakes in `tool/testing/live/wrong`, hooks, callbacks, types, sets and aggregates among them | TOOLING-9 | for a corpus of 40 wrong programs, each error names the author's file, line and column |
| TOOLING-11 | Server test runner. **First version works** (8.7) | TOOLING-9 | pass, fail, wrong SQLSTATE, crash, hang, trap and leak are each reported correctly, with the right test blamed when 8 run at once |
| TOOLING-12 | Fault points, sweep, nothrow audit, controls | TOOLING-11, RUNTIME-W2 | every control is caught; the sweep passes on `runtime/pgood` for all majors |
| TOOLING-13 | Upgrade, regress and isolation suites | TOOLING-11, CODEGEN-W14 | Upgrades **done** (04 section 11): a missing script, a wrong one, a removed function and one that takes something else are each told. Regress and isolation files are not built |
| TOOLING-14 | Property helpers. **Next version**: `verify.property` does it for logic, with shrinking and replay, and in a server `random()` after `setseed` makes the input, as in `bloodstore`'s comparison with `hstore` | TOOLING-11, TYPES-W3 | a planted conversion bug is found and shrunk; the token replays it |
| TOOLING-15 | Sanitizer and Valgrind modes. **Next version**: they need a Postgres that is built for them, and assert builds with `CLOBBER_FREED_MEMORY` and the leak check find the common mistakes | TOOLING-2, TOOLING-11 | planted bugs are reported |
| TOOLING-16 | `pgood lsp` | TOOLING-6, TOOLING-P6 | recorded sessions pass; switching majors changes diagnostics; excluded code is marked |
| TOOLING-16a | `pgood show` **Done**, with `tool/index` | RULES-W10 | someone who knows only Postgres's name for a function can call it without opening a generated file. `pgood show pgood` is docs/reference.md; a test compares the page with the sources, and refuses a new name that is in no list or has no comment |
| TOOLING-16b | Editor extensions, after 1.0 | TOOLING-16 | each starts the server in a new project |
| TOOLING-17 | Bench | TOOLING-11 | reports overhead against C with intervals |
| TOOLING-18 | `package`: tar, symbols, licenses, any CPU **Done** (12.2) | TOOLING-7, BINDINGS-W11 | a tar built in each container installs, loads and is removed; no local path in any shipped file; two builds are identical |
| TOOLING-18b | `deb`, `rpm`, PGXN, after 1.0 | TOOLING-18 | packages install, upgrade and remove with the system's own tools |
| TOOLING-19 | `doctor`, `clean` **Done** (2.2 says what was left out) | TOOLING-8 | each `doctor` check has been seen to find what it looks for |
| TOOLING-20 | Templates, examples, documentation tests **Done**: `tool/testing/live/src/docs_tests.blood` compiles each block of the pages and runs the tests in them, `tool/tutorial/run` does the tutorial. The sketches in `docs/plan` stay out | TOOLING-11 | all build and pass on all majors; every documentation block compiles |
| TOOLING-21 | The runs of section 14, each one command | TOOLING-11, TOOLING-12, RULES-W10 | all pass; the clean machine passes offline after `init` |
| TOOLING-22 | Archives and installer **Ready** (12.4), made by hand on each host; no release yet | TOOLING-18 | a release installs on three hosts with only documented prerequisites |
| TOOLING-23 | `[[library]]`, after 1.0 | TOOLING-22 | two libraries that need different versions of a third are refused with both names; a library's entities and tests work in two extensions |

## 21. Requirements served

| Requirement | Here |
|---|---|
| R1, R2, R15 | `expand`; bindings generated per install and cached; layout checks |
| R3 | 8.4 invariants, 10 fault sweep |
| R4 | `raw` template, `rawscan` example, link check for direct calls |
| R5 | context invariants, `contexts` example |
| R6 | round-trip properties, `labels` example, copy costs in the benchmark suite |
| R7 | all sections |
| R8 | 5.3, 6.4, 6.5, 7, 9.1, 14 |
| R9 | 4 |
| R14 | a test of the rules; unreviewed items in the build report |
| R16 | 3.1 and 5.5: one instance, image and port per checkout and major; 6.1: per-project store and locks; 8.4: one cluster and image per test run; TOOLING-P8 for Blood's shared cache |
| R10 | No Rust in the tool, runtime or tests. C is limited to the catch helper of 02, generated wrappers and entry points, and the test support file. None of it holds logic. |
