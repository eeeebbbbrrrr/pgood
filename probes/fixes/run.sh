#!/bin/sh
# usage: PG_BIN=<install>/bin sh run.sh    (builds fix.c, starts a scratch server, stops it)
set -e
cd "$(dirname "$0")"
S=$(mktemp -d /tmp/pgfixXXXX)
trap 'rm -rf "$S"' EXIT
clang -O1 -w $EXTRA_CFLAGS -I"$($PG_BIN/pg_config --includedir-server)" -bundle -bundle_loader "$PG_BIN/postgres" fix.c -o "$S/fix.dylib"
"$PG_BIN/initdb" -D "$S/d" -U postgres --no-sync -A trust >/dev/null 2>&1
printf "listen_addresses=''\nunix_socket_directories='%s'\nport=29444\nfsync=off\n" "$S" >>"$S/d/postgresql.conf"
"$PG_BIN/pg_ctl" -D "$S/d" -l "$S/log" -w start >/dev/null
"$PG_BIN/psql" -X -At -h "$S" -p 29444 -U postgres -v so="$S/fix.dylib" -f fix.sql 2>&1 || true
"$PG_BIN/pg_ctl" -D "$S/d" -w -m immediate stop >/dev/null || true
grep -E 'TRAP|PANIC|signal' "$S/log" || true
