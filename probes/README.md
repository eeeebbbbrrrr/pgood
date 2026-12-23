# Probes

**This directory is being emptied.** What is left checks code that PGOOD keeps: the generator, the runtime and the analyzer. Each check moves to `blood test` or `pgood test`, and its directory is then deleted. Add nothing here. Probes that only answered a question are already gone; [PROBES.md](../docs/plan/PROBES.md) and the specs have the answers.

## Running them

You need [the right Blood](#the-blood-they-need), clang, and one or more Postgres installs with server headers.

```sh
PG_BINS="/path/to/17/bin /path/to/18/bin" probes/run     # everything
probes/run runtime                                       # one area
probes/run -v runtime/cancel                             # one probe, with every check
probes/run -l                                            # what each probe proves
```

On Debian and Ubuntu, `PG_BINS` defaults to every server under `/usr/lib/postgresql`. Elsewhere it defaults to the `pg_config` on your `PATH`. `-j N` sets how many run at once (4 by default), and `KEEP=1` keeps the working directory of a failure. Every probe starts its own server on a private socket and stops it.

`probes/linux/run` does the same on Linux, in a container with Blood, clang and the PGDG servers for 15 to 19. It takes the same arguments and needs only Docker.

## The Blood they need

PGOOD needs a build of Blood that is not in a release yet. In released 0.0.19 a trap returns to C through a jump buffer, and every call from Postgres pays for that: up to three times what pgrx costs ([02, section 11](../docs/plan/02-runtime-safety.md#11-performance)). The build adds `blood build --host-trap`, which calls C at the moment of a trap instead. Without it the probes do not build.

[`tool/blood/pin`](../tool/blood/pin) names the commit. [`tool/pgood/package.blood`](../tool/pgood/package.blood) names it too, for Blood's own packages: change both, then run `blood pkg lock` in `tool/`. [`tool/blood/build.sh`](../tool/blood/build.sh) builds it. You need `git`, clang and Blood 0.0.19, which compiles the new one:

```sh
SEED=/path/to/0.0.19/blood tool/blood/build.sh     # a few minutes; BLOOD_JOBS=4 limits the cores
export PATH="$PWD/.dev/blood-<commit>:$PATH"          # the line that it prints
```

Both report version 0.0.19, so `probes/run` looks for the file that the script leaves beside the compiler, and stops with these instructions if another `blood` is first on your `PATH`. `ANY_BLOOD=1` skips that check. The container builds the same commit for itself. To move to another commit, change `pin` and run every probe.
