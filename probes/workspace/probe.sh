# proves: A1, A3: four packages with layers over std.Unsafe run in a server; aborted frames and subtransaction rollback work
# needs: blood pg
# modes: dev release
fns='greet child guarded run trap swallow deletes_n nest_level'
EXPORTS="Pg_magic_func $(for f in $fns; do echo "$f pg_finfo_$f"; done | tr '\n' ' ')"
blood_lib glue ws.a
build() { local o=$1; shift; shim "$o.o" shim.c "$@"; link_so "$o.so" "$o.o" ws.a; }
build ws; build nomark -DABORTS=0; build nounwind '-DUNWIND=&& 0'
loop() { sed "s/:n /$2 /" trap_in_subxact.sql > loop.sql; sql -v so="$PWD/$1.so" -f loop.sql | plain; }

pg_up
sql -v so="$PWD/ws.so" -f probe.sql | plain | sed -E 's/#[0-9a-f]{64}//' > got
same "output" expected got
survived() { printf "NOTICE:  caught %s, transaction depth 1\n0\nalive|hello, still" "$1"; }
is "2,000 traps in open subtransactions, caught by PL/pgSQL" "$(survived 2000)" "$(loop ws 2000)"
no_crash

echo "\\ir setup.sql
select swallow('select 1/0');" > swallow.sql
o=$(sql -v so="$PWD/nomark.so" -f swallow.sql | plain)
is "control: without the abort mark, a catch hides the error" 5 "$(echo "$o" | tail -1)"
note "and leaves this behind: $(echo "$o" | grep -m1 WARNING)"
no_crash "the abort-mark control leaves the server up"
o=$(loop nounwind 3)
[ "$o" != "$(survived 3)" ] && ok "control: without the rollback, three such traps break the session" || bad "control: without the rollback, three such traps break the session" "$o"
note "that control: $(grep -m1 -oE "TRAP: [^,]*|terminated by signal.*" "$WORK/pg.log" || echo "$o" | tail -1)"
