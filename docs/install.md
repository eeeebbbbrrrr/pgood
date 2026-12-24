# Installing Aorta

Aorta runs on macOS with Apple silicon, and on Linux with x86-64 or arm64 and glibc 2.34 or later: Debian 12, Ubuntu 22.04, RHEL 9 and everything after them.

**1. What it needs.** `git`, a C compiler, clang 19 or later (Apple: 17), and what it takes to build Postgres.

| | |
|---|---|
| macOS | `xcode-select --install` |
| Debian 13, Ubuntu 25.04 and later | `sudo apt install git curl clang binutils make perl bison flex libreadline-dev zlib1g-dev libc6-dev` |
| Debian 12, Ubuntu 24.04 | the same with `clang-19` in place of `clang` |
| Ubuntu 22.04 | the same with `clang-19` from [apt.llvm.org](https://apt.llvm.org) |
| RHEL 9 and its relatives, Fedora | `sudo dnf install git curl clang binutils make perl bison flex readline-devel zlib-devel glibc-devel tar gzip` |

**2. Aorta itself**, for your user alone, built from source on your machine:

```sh
curl -fsSL https://raw.githubusercontent.com/eeeebbbbrrrr/aorta/main/install.sh | sh
```

We give out no programs, only source. Aorta needs changes to Blood that are not in a release yet, so the script builds [our fork of Blood](https://github.com/eeeebbbbrrrr/blood) first, and then Aorta with it. Blood is written in Blood. So it gets the official release of the Blood project, compares its checksum with the one in [`tool/blood/pin`](../tool/blood/pin), compiles the fork with it, and deletes it. Read [the script](../install.sh) first, if you like.

Everything goes into `~/.aorta`, and nothing else on your machine changes. The first time takes a few minutes, most of them for Blood. At the end it says whether anything is missing, and prints the line that puts `aorta` on your `PATH`. For zsh:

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

**Updating.** `aorta self-update` builds the newest version. It builds Blood again only if Aorta needs another one. Versions stay side by side in `~/.aorta/releases`. A project names its version in `aorta.toml`, and another one refuses it and says what to do; `aorta self-update 0.1.0` gets a particular one.

**Completions.** `aorta --completions zsh` prints them, also for `bash` and `fish`. For zsh: `aorta --completions zsh > "${fpath[1]}/_aorta"`; for bash: `eval "$(aorta --completions bash)"` in `~/.bashrc`.

**Removing.** `aorta stop --all`, then `rm -rf ~/.aorta`. If `rm` is refused, `chmod -R u+w ~/.aorta` first.
