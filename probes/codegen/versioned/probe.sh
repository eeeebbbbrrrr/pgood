# proves: CODEGEN-P7: a versioned library is left behind by re-creating every C function; comparing catalogs proves an upgrade script
# needs: blood pg
cp -R "$PROBES/codegen/common/." .; . ./lib.sh; project "$PG_MAJOR"
blood_lib glue geo.a; geo_so geo.so
# 1.1 answers differently, so it is visible which library ran.
sed -i.bak 's/"nowhere#\$n"/"1.1#$n"/' geo/src/geo.blood; must grep -q '1.1#' geo/src/geo.blood
blood_lib glue geo.a; geo_so geo11.so

image; pg_up
printf "default_version = '1.1'\nrelocatable = true\n" > "$EXTDIR/geo.control"
cp geo.so "$LIBDIR/geo-1.0$SUFFIX"; cp geo11.so "$LIBDIR/geo-1.1$SUFFIX"
awk -f order.awk nodes.sql > install.sql
at() { sed "s|MODULE_PATHNAME|\$libdir/geo-$1|"; }
at 1.0 < install.sql > "$EXTDIR/geo--1.0.sql"; at 1.1 < install.sql > "$EXTDIR/geo--1.1.sql"
echo "create function geo_new() returns int4 immutable language c as '\$libdir/geo-1.1', 'geo_branch';" | tee new.sql >> "$EXTDIR/geo--1.1.sql"
repoint() { awk '/^CREATE FUNCTION/ {sub(/CREATE/, "CREATE OR REPLACE"); on=1} on {print} /;$/ {on=0}' install.sql | at 1.1; }
{ cat new.sql; repoint; } > "$EXTDIR/geo--1.0--1.1.sql"

db() { local d=$1; shift; sql -c "create database $d" >/dev/null; "$PG_BIN/psql" -X -At -h "$WORK" -U postgres -d "$d" "$@" 2>&1; }
in_db() { local d=$1; shift; "$PG_BIN/psql" -X -At -h "$WORK" -U postgres -d "$d" "$@" 2>&1; }
libs="select string_agg(distinct probin, ',') from pg_proc where probin like '%geo%'"
db up -c "create extension geo version '1.0'" -c "create view v as select geo_label(null, 3) as l" > /dev/null
is "1.0 uses its own library" '$libdir/geo-1.0 nowhere#3' "$(in_db up -c "$libs" -c 'select l from v' | paste -s -d ' ' -)"
says "the update succeeds with a view on one function" "^ALTER EXTENSION" in_db up -c "alter extension geo update to '1.1'"
is "every function moved, and the view survives" '$libdir/geo-1.1 1.1#3' "$(in_db up -c "$libs" -c 'select l from v' | paste -s -d ' ' -)"
db fresh -c "create extension geo version '1.1'" >/dev/null
in_db up -f catalog.sql > up.txt; in_db fresh -f catalog.sql > fresh.txt
is "the comparison saw every member, not two empty lists" "$(($(grep -c "^--@" nodes.sql) - 1))" "$(grep -vc "^type" fresh.txt)"   # less both type nodes, plus geo_new
note "types listed as members: $(grep "^type" fresh.txt | sed "s/ ::.*//" | paste -s -d , -)"
same "upgraded and fresh catalogs are the same" fresh.txt up.txt

# Controls: each kind of mistake an author can make in an upgrade script.
script() { cat > "$EXTDIR/geo--1.0--1.1.sql"; sql -c 'drop database if exists bad' >/dev/null; db bad -c "create extension geo version '1.0'" -c "alter extension geo update to '1.1'" >/dev/null; in_db bad -f catalog.sql > bad.txt; diff fresh.txt bad.txt > bad.diff; }
script < new.sql
is "control: without re-creating them, old functions keep the old library" '$libdir/geo-1.0,$libdir/geo-1.1' "$(in_db bad -c "$libs")"
{ cat new.sql; repoint | awk '/geo_distance\(/ {on=1} on {sub(/ PARALLEL SAFE/, "")} /;$/ {on=0} {print}'; } | script
is "control: a lost PARALLEL SAFE is found, and only that" "< function geo_distance(geo_point,geo_point)" "$(grep '^<' bad.diff | sed 's/ ::.*//')"
repoint | script
is "control: a missing object is found" "< function geo_new()" "$(grep '^[<>]' bad.diff | sed 's/ ::.*//')"
no_crash
