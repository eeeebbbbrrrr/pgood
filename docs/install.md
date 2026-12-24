# Installing PGOOD

> There is no release yet, so for now [build it from this repository](../tool/cli/README.md).

PGOOD runs on macOS with Apple silicon, and on Linux with x86-64 or arm64 and glibc 2.34 or later: Debian 12, Ubuntu 22.04, RHEL 9 and everything after them.

**1. What it needs.** A C compiler, clang 16 or later, and what it takes to build Postgres.

| | |
|---|---|
| macOS | `xcode-select --install` |
| Debian 13, Ubuntu 24.04 and later | `sudo apt install curl clang binutils make perl bison flex libreadline-dev zlib1g-dev libc6-dev` |
| Debian 12 | the same with `clang-16` in place of `clang` |
| Ubuntu 22.04 | the same with clang from [apt.llvm.org](https://apt.llvm.org) |
| RHEL 9 and its relatives, Fedora | `sudo dnf install curl clang binutils make perl bison flex readline-devel zlib-devel glibc-devel tar gzip` |

**2. PGOOD itself**, for your user alone, with the Blood compiler that it uses:

```sh
curl -fsSL https://github.com/eeeebbbbrrrr/pgood/releases/latest/download/install.sh | sh
```

It checks the download, puts it in `~/.pgood/releases`, and links `~/.local/bin/pgood` to it. At the end `pgood doctor` says whether anything is missing, and how to get it.

**3. Your first extension.** [The tutorial](tutorial.md) goes on from here. In short:

```sh
pgood init 18          # builds a Postgres to develop with, about a minute
pgood new geo
cd geo
pgood run              # psql, with your extension in it
```

To develop against a Postgres that you have, give `init` its `pg_config`. It needs the server's headers: `postgresql-server-dev-18` on Debian and Ubuntu, `postgresql18-devel` on Red Hat. One that was built with assertions is good to develop with, but `pgood package` refuses it, because its libraries fit nobody else's server: name another then, as in `pgood package --pg-config /path/to/pg_config`. For a Postgres that pgood built, it sees to that itself.

**Updating.** Run the installer again. Releases stay side by side in `~/.pgood/releases`. A project names its release in `pgood.toml`, and another one refuses it and says what to do; `install.sh | sh -s -- 0.1.0` gets a particular release.

**Completions.** `pgood --completions zsh` prints them, also for `bash` and `fish`. For zsh: `pgood --completions zsh > "${fpath[1]}/_pgood"`; for bash: `eval "$(pgood --completions bash)"` in `~/.bashrc`.

**Removing.** `pgood stop --all`, then `rm -rf ~/.pgood ~/.local/bin/pgood`. If `rm` is refused, `chmod -R u+w ~/.pgood` first.
