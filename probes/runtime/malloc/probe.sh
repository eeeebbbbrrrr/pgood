# proves: RUNTIME-P8: the final link can give a library its own malloc that counts and limits; small blocks bypass it
# needs: blood pg
EXTRA_C=count.c; . "$PROBES/runtime/common/build.sh"
sql -q -v so="$PWD/rt.so" -c '\set so '"$PWD/rt.so" -f /dev/stdin <<'Q'
create function held() returns bigint language c as :'so';
create function allow(bigint) returns void language c as :'so';
Q
set -- $(q 'select alloc(10)' 'select held()' 'select alloc(100000000)' 'select held()')
[ "${3:-0}" -gt 800000000 ] && ok "P8: 800 MB in a Blood Vec are counted" || bad "P8: 800 MB in a Blood Vec are counted" "$*"
is "P8: and given back when it is dropped" "$2" "$4"
OUT=$(q 'select allow(1000000)' 'select alloc(1000000) > 0' 'select alloc(1000) >= 0' 'select allow(0)' 'select alloc(1000000) > 0')
is "P8: over a limit, an allocation is 53200 and the backend carries on" "1 t t" "$(echo $(echo "$OUT" | grep -c '53200: Blood trap') $(echo "$OUT" | grep '^t$'))"
# Postgres itself is not affected: its own malloc is libc's.
is "Postgres allocates past the limit" 50000000 "$(q 'select allow(1000)' "select length(repeat('x', 50000000))" | tail -1)"
set -- $(q 'select traps(100)' 'select held()' 'select traps(20000)' 'select held()')
is "P8: 20,000 leaked small vectors are invisible, because small blocks come from mmap" "$1" "$2"
no_crash
