# Aorta

PostgreSQL extensions written in [Blood](https://blood-lang.org). 🩸

```blood
namespace hello

/// What each of `people` gets of `total`.
@pg.fn(immutable, parallel_safe)
pub fn share(total: i64, people: i64) -> i64 fails { aorta.Error } {
    if people <= 0 { fail aorta.Error.new(pgsys.ERRCODE_INVALID_PARAMETER_VALUE, "nobody to share with") }
    total / people
}

@pg.test(error: "nobody to share with")
pub fn sharing_needs_people() fails { aorta.Error } { let _ = share(10, 0)? }
```

That is a whole extension. There is no SQL to write, and no control file:

```sh
aorta new hello && cd hello     # a project with this in it
aorta run                       # builds it, creates it in a Postgres server of its own, opens psql
aorta test                      # runs its tests, also inside a server
```

```text
hello=# select share(10, 3);
 share 
-------
     3
```

**[Start with the tutorial](docs/tutorial.md)**: from a clean machine to an extension with a type, a set and a hook that you can give to others. To look around first, see [the examples](examples/README.md), [the reference](docs/reference.md) and [the documentation](docs/README.md).

> [!NOTE]
> **This is early.** What works: functions, sets, aggregates, triggers, operators, casts, types of your own, [hooks and callbacks](docs/callbacks.md), [queries](docs/queries.md), tests, and packages, on Postgres 15 to 19. For background workers and shared memory there is no API of our own yet, but you can call Postgres's own functions for them.

Aorta aims to be for Blood what [pgrx](https://github.com/pgcentralfoundation/pgrx) is for Rust: a framework and a complete development environment for writing full-featured Postgres extensions.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/eeeebbbbrrrr/aorta/main/install.sh | sh
```

This builds everything from source, in a few minutes, and puts it into `~/.aorta`. Nothing else on your machine changes. At the end it prints the line that puts `aorta` on your `PATH`. `aorta self-update` gets a newer version. [More about installing](docs/install.md).

### What you need

| | |
|---|---|
| **macOS** | Apple silicon, with Xcode or its command line tools 16.3 or later (Apple clang 17) |
| **Linux** | glibc 2.34 or later: Debian 12, Ubuntu 22.04, RHEL 9 and everything after them. x86-64 or arm64 |
| **Processor** | on x86-64, Intel Haswell, AMD Zen or newer |
| **Memory** | 8 GB, for building Blood. With more it goes faster |
| **Disk** | 4 GB free while it installs. About 230 MB stay, and each Postgres that you develop with adds to that |

You do not need to have Postgres. `aorta init 18` builds one to develop with, or uses one that is there: `aorta init /path/to/pg_config`. It can be 15, 16, 17, 18 or 19.

These commands install the programs that Aorta needs, such as `git` and clang 19 or later (Apple: 17), and what it takes to build a Postgres:

| System | Install them with |
|---|---|
| macOS | `xcode-select --install` |
| Debian 13, Ubuntu 25.04 and later | `sudo apt install git curl clang binutils make perl bison flex libreadline-dev zlib1g-dev libc6-dev` |
| Debian 12, Ubuntu 24.04 | the same with `clang-19` in place of `clang` |
| Ubuntu 22.04 | the same with `clang-19` from [apt.llvm.org](https://apt.llvm.org) |
| RHEL 9 and its relatives, Fedora | `sudo dnf install git curl clang binutils make perl bison flex readline-devel zlib-devel glibc-devel tar gzip` |

You do not need to install Blood either. **Aorta has its own version of the Blood compiler**: [our fork](https://github.com/eeeebbbbrrrr/blood), at one commit that is [pinned here](tool/blood/pin), with fixes that Postgres extensions need and that no release of Blood has yet. The installer builds it into `~/.aorta`, where only `aorta` uses it. It does not touch a Blood of yours. Alpine and other systems with musl, Macs with Intel processors, and Windows are not supported. `aorta doctor` says whether anything is missing, and how to get it.

## The idea

Postgres's internal C functions come with rules that C cannot express: this result must be closed, that pointer dies with its memory context, this call needs a transaction. Aorta reads Postgres's own source to learn those rules, then generates Blood code that states them in its types. **Breaking a rule becomes a compile error**, as far as Blood's types can express it. There are no runtime checks for misuse, and no logic hidden in C.

## Goals

- **Bindings:** our own generator, which learns from Postgres's headers and source.
- **Direct access:** use Postgres pointers and call Postgres functions from your own Blood code.
- **Error handling:** Postgres errors and Blood failures cross the boundary safely in both directions.
- **Memory contexts:** allocate in, switch between and tie values to Postgres memory contexts.
- **Zero-copy types:** share data between Blood and Postgres types, including varlena and TOAST values, without needless copies.
- **SQL generation:** extension SQL comes from your Blood source.
- **Tooling:** create, run, test, package and upgrade an extension from one command-line tool.

## Status

This is a first version: the bindings in both directions, with safe APIs for queries, settings and memory. Safe APIs for background workers, WAL, shared memory and access methods come next. Until then you use the generated bindings for them.

Blood itself is early pre-alpha, with no backward compatibility before 1.0, so Aorta will be experimental for as long as Blood is.

## License

[PostgreSQL License](LICENSE).
