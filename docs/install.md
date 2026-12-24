# Installing Aorta

> There is no release yet, so for now [build it from this repository](../tool/cli/README.md).

Aorta runs on macOS with Apple silicon, and on Linux with x86-64 or arm64 and glibc 2.34 or later: Debian 12, Ubuntu 22.04, RHEL 9 and everything after them.

**1. What it needs.** A C compiler, clang 16 or later, and what it takes to build Postgres.

| | |
|---|---|
| macOS | `xcode-select --install` |
| Debian 13, Ubuntu 24.04 and later | `sudo apt install curl clang binutils make perl bison flex libreadline-dev zlib1g-dev libc6-dev` |
| Debian 12 | the same with `clang-16` in place of `clang` |
| Ubuntu 22.04 | the same with clang from [apt.llvm.org](https://apt.llvm.org) |
| RHEL 9 and its relatives, Fedora | `sudo dnf install curl clang binutils make perl bison flex readline-devel zlib-devel glibc-devel tar gzip` |

**2. Aorta itself**, for your user alone, with the Blood compiler that it uses:

```sh
curl -fsSL https://github.com/eeeebbbbrrrr/aorta/releases/latest/download/install.sh | sh
```

Everything goes into `~/.aorta`, and nothing else on your machine changes. At the end it says whether anything is missing, and prints the line that puts `aorta` on your `PATH`. For zsh:

```sh
echo 'export PATH="$HOME/.aorta/bin:$PATH"' >> ~/.zshrc
export PATH="$HOME/.aorta/bin:$PATH"
```

**3. Your first extension.** [The tutorial](tutorial.md) goes on from here. In short:

```sh
aorta init 18          # builds a Postgres to develop with, about a minute
aorta new geo
cd geo
aorta run              # psql, with your extension in it
```

To develop against a Postgres that you have, give `init` its `pg_config`. It needs the server's headers: `postgresql-server-dev-18` on Debian and Ubuntu, `postgresql18-devel` on Red Hat. One that was built with assertions is good to develop with, but `aorta package` refuses it, because its libraries fit nobody else's server: name another then, as in `aorta package --pg-config /path/to/pg_config`. For a Postgres that aorta built, it sees to that itself.

**Updating.** `aorta self-update`. Releases stay side by side in `~/.aorta/releases`. A project names its release in `aorta.toml`, and another one refuses it and says what to do; `aorta self-update 0.1.0` gets a particular one.

**Completions.** `aorta --completions zsh` prints them, also for `bash` and `fish`. For zsh: `aorta --completions zsh > "${fpath[1]}/_aorta"`; for bash: `eval "$(aorta --completions bash)"` in `~/.bashrc`.

**Removing.** `aorta stop --all`, then `rm -rf ~/.aorta`. If `rm` is refused, `chmod -R u+w ~/.aorta` first.
