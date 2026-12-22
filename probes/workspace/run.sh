#!/bin/sh
# usage: PG_BIN=<install>/bin sh run.sh [--dev|--release]    (builds, starts a scratch server, stops it)
cd "$(dirname "$0")" || exit 1
S=$(mktemp -d /tmp/pgwsXXXX); trap 'rm -rf "$S"' EXIT
cp -R pgsys pgood ext glue workspace.blood shim.c "$S"
(cd "$S" && blood build glue --emit staticlib "${1:---release}" -o l.a) >"$S/log" 2>&1 || { cat "$S/log"; exit 1; }
clang -O1 -w $EXTRA_CFLAGS -I"$("$PG_BIN/pg_config" --includedir-server)" -bundle -bundle_loader "$PG_BIN/postgres" \
    "$S/shim.c" "$S/l.a" -o "$S/ws.dylib" || exit 1
"$PG_BIN/initdb" -D "$S/d" -U postgres --no-sync -A trust >/dev/null 2>&1
printf "listen_addresses=''\nunix_socket_directories='%s'\nport=29445\nfsync=off\n" "$S" >>"$S/d/postgresql.conf"
"$PG_BIN/pg_ctl" -D "$S/d" -l "$S/server.log" -w start >/dev/null
"$PG_BIN/psql" -X -At -h "$S" -p 29445 -U postgres -v so="$S/ws.dylib" -f t.sql 2>&1
"$PG_BIN/pg_ctl" -D "$S/d" -w -m immediate stop >/dev/null
grep -E 'TRAP|PANIC|signal' "$S/server.log" || true
