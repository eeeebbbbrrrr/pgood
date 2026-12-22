# proves: CODEGEN-P8, P14: one entry signature, base type, operators, btree class, aggregate, arity check, tombstone, magic block, export list
# needs: blood pg
# modes: dev release
cp -R "$PROBES/codegen/common/." .; . ./lib.sh
author=$(grep -n 'v\[n.to_u64()\]' geo/src/geo.blood | cut -d: -f1); project "$PG_MAJOR"
blood_lib glue geo.a --emit-header bodies.h
is "every body in the header has the one signature" "$(grep -c '^PGOOD_FUNCTION' wrappers.c)" \
  "$(grep -cE '^extern int32_t geo_body_[a-z_]+\(uint64_t fc, uint64_t a, uint64_t \*out, int32_t \*isnull\);' bodies.h)"
geo_so geo.so
is "exports the magic function, wrappers, tombstone, and nothing else" "$(public wrappers.c | sort)" "$(exported geo.so)"
HIDE=nothing; shim wrappers.o wrappers.c; EXPORTS= link_so open.so wrappers.o geo.a
says "control: without a list, bodies and the runtime show" "^(geo_body_|blood_)" exported open.so
geo_so strict.so -DARITY_MUST_MATCH

awk -f order.awk nodes.sql > install.sql
image; pg_up
printf "default_version = '1.0'\nmodule_pathname = '\$libdir/geo'\nrelocatable = true\n" > "$EXTDIR/geo.control"
{ echo '\echo Use "CREATE EXTENSION geo" to load this file. \quit'; cat install.sql; } > "$EXTDIR/geo--1.0.sql"
cp geo.so "$LIBDIR/geo$SUFFIX"
sql -a -f checks.sql | plain > got
sed "s/@LINE@/$author/" expected > want
same "output" want got
sql -c 'create extension geo' >/dev/null
is "this major's branch" "$([ "$PG_MAJOR" -ge 17 ] && echo 17 || echo 16)" "$(sql -c 'select geo_branch()')"
if [ "$PG_MAJOR" -ge 18 ]; then
  is "the server reports the library's version" "geo|1.0" "$(sql -c 'load $$geo$$' -c "select module_name, version from pg_get_loaded_modules() where module_name = 'geo'" | tail -1)"
fi
no_crash

# In a new session, because this one has the good library loaded.
sql -c 'drop extension geo' >/dev/null; cp strict.so "$LIBDIR/strict$SUFFIX"
sed 's/libdir\/geo/libdir\/strict/' "$EXTDIR/geo.control" > c && cp c "$EXTDIR/geo.control"
says "control: an arity check with != breaks type input" "declared with 3 arguments, but the loaded library expects 1" sql -c 'create extension geo' -c "select '1,1'::geo_point"
