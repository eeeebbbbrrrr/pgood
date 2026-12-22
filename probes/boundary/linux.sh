#!/usr/bin/env bash
# Runs the boundary probe on Linux against every installed Debian or PGDG server.
# Needs blood, clang and postgresql-server-dev-NN. Run as a normal user.
set -euo pipefail
src=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
cp -r "$src" "$work/b"; cd "$work/b"
{ echo '{ global: Pg_magic_func;'
  sed -nE 's/^PG_FUNCTION_INFO_V1\(([a-z_0-9]+)\).*/\1; pg_finfo_\1;/p' shim.c
  echo 'local: *; };'; } > exports.map
for mode in dev release; do
  blood build boundary --emit staticlib --$mode -o "$work/$mode.a"
  for bin in /usr/lib/postgresql/*/bin; do
    v=$(basename "$(dirname "$bin")"); o="$work/$v-$mode"; mkdir "$o"
    clang -w -O2 -fPIC -I"$("$bin/pg_config" --includedir-server)" -c shim.c -o "$o/shim.o"
    clang -shared -o "$o/boundary.so" "$o/shim.o" "$work/$mode.a" -Wl,--gc-sections -Wl,--version-script=exports.map
    # A new cluster each time, so no function can still point at another build.
    "$bin/initdb" -D "$o/data" -A trust >/dev/null
    "$bin/pg_ctl" -D "$o/data" -l "$o/log" -o "-k $o -c listen_addresses=''" -w start >/dev/null
    "$bin/psql" -X -h "$o" -v so="$o/boundary.so" -f probe.sql postgres > "$o/out" 2>&1 || true
    "$bin/pg_ctl" -D "$o/data" -m fast -w stop >/dev/null
    grep -qE 'terminated by signal|PANIC' "$o/log" && echo "CRASH $v $mode"
    echo "$v $mode $(sed -E 's/int\.c:[0-9]+/int.c:N/' "$o/out" | md5sum | cut -c1-12)"
  done
done
cat "$o/out"
