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
