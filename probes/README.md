# Probes

Small programs that test an assumption the design depends on. They are evidence, not framework code, and the C here is a hand-written stand-in for what PGOOD would generate. Results are in [`docs/plan/PROBES.md`](../docs/plan/PROBES.md).

## `boundary`

Needs Blood 0.0.19, clang and a Postgres install. On macOS, from `probes/boundary`:

```sh
blood build boundary --emit staticlib --release -o /tmp/libboundary.a
clang -O2 -I"$(pg_config --includedir-server)" -c shim.c -o /tmp/shim.o
clang -bundle -bundle_loader "$(pg_config --bindir)/postgres" -o /tmp/boundary.dylib /tmp/shim.o /tmp/libboundary.a
psql -X -v so=/tmp/boundary.dylib -f probe.sql
```

Two of the statements are meant to fail; the script says which.

On Debian or Ubuntu with PGDG packages, `linux.sh` builds and runs it against every installed server.

## `workspace`

Four packages in the arrangement PGOOD uses: raw bindings, runtime, the author's code, and glue. Borrowed text, child contexts, nested SPI, recovery in a subtransaction, 2,000 traps and 20,000 caught errors.

```sh
PG_BIN=/path/to/postgres/bin sh probes/workspace/run.sh            # or: run.sh --dev
```

The script starts its own server in a temporary directory and stops it. Set `EXTRA_CFLAGS` if the server headers need more include paths, for example ICU's.

## `fixes`

A C extension that runs the corrected designs F1 to F6 and F10 next to controls that still fail. The last control ends its session on purpose, so the script finishes with a lost connection.

```sh
PG_BIN=/path/to/postgres/bin sh probes/fixes/run.sh
```

## `pgapi-shape`

The generated API in miniature, over C stubs; no Postgres needed. `reject/` holds eight programs that must not compile.

```sh
sh probes/pgapi-shape/run.sh
```

## `pgapi-names`

Checks that C names can be used unchanged for types, accessors and callback companions. Run `blood test .` in the directory.
