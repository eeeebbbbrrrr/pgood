# Probes

**This directory is being emptied.** What is left checks code that PGOOD keeps: the generator and the analyzer. `runtime/common` is shared setup for the callbacks, codegen and cost probes. Each check moves to `blood test` or `pgood test`, and its directory is then deleted. Add nothing here. Probes that only answered a question are already gone; [PROBES.md](../docs/plan/PROBES.md) and the specs have the answers.

## Running them

You need [the right Blood](#the-blood-they-need), clang, and one or more Postgres installs with server headers.

```sh
PG_BINS="/path/to/17/bin /path/to/18/bin" probes/run     # everything
probes/run bindings                                      # one area
probes/run -v bindings/callbacks                         # one probe, with every check
probes/run -l                                            # what each probe proves
```

On Debian and Ubuntu, `PG_BINS` defaults to every server under `/usr/lib/postgresql`. Elsewhere it defaults to the `pg_config` on your `PATH`. `-j N` sets how many run at once (4 by default), and `KEEP=1` keeps the working directory of a failure. Every probe starts its own server on a private socket and stops it.

`probes/linux/run` does the same on Linux, in a container with Blood, clang and the PGDG servers for 15 to 19. It takes the same arguments and needs only Docker.

## The Blood they need

[tool/blood](../tool/blood/README.md) says how to build it. `probes/run` stops if another `blood` is first on your `PATH`; `ANY_BLOOD=1` skips that check.
