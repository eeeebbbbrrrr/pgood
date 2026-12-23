# proves: A4: two PGOOD libraries in one backend call each other through errors and traps, and each keeps its own state
# needs: blood pg
# modes: dev release
w=$PROBES/workspace; cp -R "$w"/ext "$w"/glue "$w"/src "$w"/rules .
MEMBERS="ext glue" BUILD_ONLY=1; . "$PROBES/runtime/common/build.sh"
{ cat "$w/fns.sql"; echo "create function defers() returns int as :'so' language c; create function frame_state() returns text as :'so' language c;"; } > fns.sql
all="pgood.o wrappers.o entries.o test.o rt.a"
for l in a b; do link_so $l.so $all ${STRIP:-}; done      # not a copy: on macOS a copy would be the same image

pg_up
sql -v dir="$PWD" -f probe.sql | plain | sed -E 's/#[0-9a-f]{64}//; s/(blood):[0-9]+/\1:N/' > got
same "output" expected got
no_crash

# The same two files, exporting everything. Postgres loads libraries with RTLD_GLOBAL.
mkdir open; EXPORTS=; for l in a b; do link_so open/$l.so $all; done
is "without an export list, a library exposes the names every Blood library shares" "blood_last_trap_code blood_last_trap_msg" "$(echo $(exported open/a.so | grep blood_last_trap))"
is "but not the rest of Blood's runtime, which is hidden in the archive" 0 "$(exported open/a.so | grep -c blood_rt)"
counts() { cat > d.sql <<X
create function pg_temp.x(text) returns int as '$PWD/$1/a.so', 'child' language c;
create function pg_temp.y(text) returns int as '$PWD/$1/b.so', 'child' language c;
create function pg_temp.dx() returns int as '$PWD/$1/a.so', 'defers' language c;
create function pg_temp.dy() returns int as '$PWD/$1/b.so', 'defers' language c;
select pg_temp.x('AB'), pg_temp.y('AB');
select pg_temp.dx() || ' ' || pg_temp.dy();
X
  sql -f d.sql | tail -1; }
is "with the list, each library counts its own deletes" "1 1" "$(counts .)"
if [ "$OS" = darwin ]; then is "control: macOS binds a library to itself even without a list" "1 1" "$(counts open)"
else
  one() { sql -c "create function pg_temp.x(text) returns int as '$PWD/open/$1.so', 'child' language c" -c "select pg_temp.x('AB')" | tail -1; }
  is "control: on Linux, without the list, either library works alone" "$(one a)" "$(one b)"
  R=$(counts open); note "both together: $(echo $R | cut -c 1-120)"
  [ "$R" != "1 1" ] && ok "and both together do not, because the second calls into the first" || bad "and both together do not, because the second calls into the first" "$R"
fi
