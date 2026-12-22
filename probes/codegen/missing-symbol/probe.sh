# proves: CODEGEN-P9: Postgres looks up a C symbol when the function is created, so upgrade chains need a tombstone for a removed one
# needs: blood pg
cp -R "$PROBES/codegen/common/." .; . ./lib.sh; project "$PG_MAJOR"
blood_lib glue geo.a; geo_so with.so; HIDE=geo_old_area; geo_so without.so -DNO_TOMBSTONE

image; pg_up
printf "default_version = '1.0'\nmodule_pathname = '\$libdir/geo'\n" > "$EXTDIR/geo.control"
awk -f order.awk nodes.sql > "$EXTDIR/geo--1.0.sql"
# 1.1 added geo_old_area and 1.2 removed it. The 1.2 library is installed while databases are still at 1.0 or 1.1.
echo "create function geo_old_area(geo_point) returns float8 strict language c as 'MODULE_PATHNAME', 'geo_old_area';" > "$EXTDIR/geo--1.0--1.1.sql"
echo "drop function geo_old_area(geo_point);" > "$EXTDIR/geo--1.1--1.2.sql"
old="create function o() returns int4 language c as '\$libdir/geo', 'geo_old_area'"
missing='could not find function "geo_old_area" in file'
fresh() { sql -c 'drop extension if exists geo cascade' -c "create extension geo version '$1'" >/dev/null; }
version() { sql -c "select extversion from pg_extension where extname = 'geo'"; }

cp with.so "$LIBDIR/geo$SUFFIX"; fresh 1.1
is "a database is at 1.1, with the function" "1.1" "$(version)"

# Replace by rename, so that no running backend sees its mapped file change.
cp without.so "$LIBDIR/x" && mv "$LIBDIR/x" "$LIBDIR/geo$SUFFIX"
says "control: without a tombstone a call gives an internal message" "$missing" sql -c "select geo_old_area('1,1')"
fresh 1.0
says "control: and the chain 1.0 to 1.2 fails" "$missing" sql -c "alter extension geo update to '1.2'"
is "leaving the database at 1.0" 1.0 "$(version)"
says "even check_function_bodies = off looks the symbol up" "$missing" sql -c 'set check_function_bodies = off' -c "$old"
says "control: that setting does skip the body of an SQL function" "^CREATE FUNCTION" sql -c 'set check_function_bodies = off' -c 'create function s() returns int4 language sql as $$select nothing_here()$$'

cp with.so "$LIBDIR/x" && mv "$LIBDIR/x" "$LIBDIR/geo$SUFFIX"
says "with one, the chain completes" "^ALTER EXTENSION" sql -c "alter extension geo update to '1.2'"
is "and the database is at 1.2" 1.2 "$(version)"
fresh 1.1
says "and a call before the update says why" "geo_old_area. is not available: it was removed in geo 1.0" sql -c "select geo_old_area('1,1')"
no_crash
