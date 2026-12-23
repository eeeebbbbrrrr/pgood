# proves: A4: two PGOOD libraries in one backend call each other through errors and traps, and each keeps its own state
# needs: blood pg
# modes: dev release
w=$PROBES/workspace; cp -R "$w"/ext "$w"/glue "$w"/pgood "$w"/pgsys "$w"/workspace.blood "$w"/shim.c "$w"/setup.sql .
blood_lib glue ws.a; shim shim.o shim.c
all=$(for f in greet child guarded run trap swallow deletes_n nest_level; do echo "$f pg_finfo_$f"; done)
EXPORTS="Pg_magic_func $(echo $all)"; for l in a b; do link_so $l.so shim.o ws.a; done

pg_up
sql -v dir="$PWD" -f probe.sql | plain | sed -E 's/#[0-9a-f]{64}//' > got
same "output" expected got
no_crash

# The same two files, exporting everything. Postgres loads libraries with RTLD_GLOBAL.
mkdir open; EXPORTS=; for l in a b; do link_so open/$l.so shim.o ws.a; done
is "without an export list, a library exposes the names every Blood library shares" "blood_last_trap_code blood_last_trap_msg" "$(echo $(exported open/a.so | grep blood_last_trap))"
is "but not the rest of Blood's runtime, which is hidden in the archive" 0 "$(exported open/a.so | grep -c blood_rt)"
deletes() { cat > d.sql <<X
create function pg_temp.x(text) returns bigint as '$PWD/$1/a.so', 'child' language c;
create function pg_temp.y(text) returns bigint as '$PWD/$1/b.so', 'child' language c;
create function pg_temp.dx() returns bigint as '$PWD/$1/a.so', 'deletes_n' language c;
create function pg_temp.dy() returns bigint as '$PWD/$1/b.so', 'deletes_n' language c;
select pg_temp.x('AB'), pg_temp.y('AB');
select pg_temp.dx() || ' ' || pg_temp.dy();
X
  [ "$1" = open ] && [ "$OS" = linux ] || sql -f d.sql | tail -1; }
is "with the list, each library deletes its own context" "1 1" "$(deletes .)"
if [ "$OS" = darwin ]; then is "control: macOS binds a library to itself even without a list" "1 1" "$(deletes open)"
else
  deletes open
  one() { sql -c "create function pg_temp.x(text) returns bigint as '$PWD/open/$1.so', 'child' language c" -c "select pg_temp.x('AB')" | tail -1; }
  is "control: on Linux, without the list, either library works alone" "$(one a)" "$(one b)"
  sql -f d.sql > both
  has "and both together lose the backend, because the second calls into the first" "connection to server was lost|server closed the connection" both
fi
