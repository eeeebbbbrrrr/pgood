# Probes

Small programs that test an assumption the design depends on. They are evidence, not framework code. C comes from prototypes of the generators ([`bindings`](bindings/), [`runtime/common`](runtime/common/)); what is written by hand is test material or a baseline. What they showed is in [`docs/plan/PROBES.md`](../docs/plan/PROBES.md).

## Running them

You need [the right Blood](#the-blood-they-need), clang, and one or more Postgres installs with server headers.

```sh
PG_BINS="/path/to/17/bin /path/to/18/bin" probes/run     # everything
probes/run runtime                                       # one area
probes/run -v runtime/errors                             # one probe, with every check
probes/run -l                                            # what each probe proves
```

On Debian and Ubuntu, `PG_BINS` defaults to every server under `/usr/lib/postgresql`. Elsewhere it defaults to the `pg_config` on your `PATH`. `-j N` sets how many run at once (4 by default), and `KEEP=1` keeps the working directory of a failure. Every probe starts its own server on a private socket and stops it.

`probes/linux/run` does the same on Linux, in a container with Blood, clang and the PGDG servers for 15 to 19. It takes the same arguments and needs only Docker.

## The Blood they need

PGOOD needs a build of Blood that is not in a release yet. In released 0.0.19 a trap returns to C through a jump buffer, and every call from Postgres pays for that: up to three times what pgrx costs ([02, section 11](../docs/plan/02-runtime-safety.md#11-performance)). The build adds `blood build --host-trap`, which calls C at the moment of a trap instead. Without it the probes do not build.

[`blood/pin`](blood/pin) names the commit, and nothing else does. [`blood/build.sh`](blood/build.sh) builds it. You need `git`, clang and Blood 0.0.19, which compiles the new one:

```sh
SEED=/path/to/0.0.19/blood probes/blood/build.sh     # a few minutes; BLOOD_JOBS=4 limits the cores
export PATH="$PWD/.dev/blood-<commit>:$PATH"          # the line that it prints
```

Both report version 0.0.19, so `probes/run` looks for the file that the script leaves beside the compiler, and stops with these instructions if another `blood` is first on your `PATH`. `ANY_BLOOD=1` skips that check. The container builds the same commit for itself. To move to another commit, change `pin` and run every probe.

## Writing one

A probe is a directory with a `probe.sh`. The runner copies the directory to a temporary place, sources [`lib.sh`](lib.sh), then sources `probe.sh`, once per server and build mode. The comments at the top are read by the runner:

```sh
# proves: P4, F2: one line saying what this shows
# needs: blood pg          pg means "run once per server"; leave it out if no server is needed
# modes: dev release       default: release. Exposed as $MODE
# platforms: darwin        default: all
# servers: 17 18           default: all given
```

- Each check prints `ok` or `FAIL`. Use the helpers: `is`, `has`, `lacks`, `same`, `runs`, `rejects`, `no_crash`. A probe that checks nothing fails.
- `must` is for setup steps; the probe stops if one fails.
- **Include a control** that shows the failure being guarded against, and label it `control: ..`.
- A program that must not compile goes through `rejects` with the expected error code, so a typo cannot count as a refusal.
- `$PG_MAJOR`, `$PG_BIN`, `$OS` and `$WORK` are set. Scripts must work with bash 3.2.
- Print measurements with `note`. They are reported but never decide the result.
- Compare with an `expected` file only when the whole output matters.
