# proves: CODEGEN-P8, P14: typed entry points, base type, operators, btree class, aggregate, NULL for a required argument, tombstone, magic block, export list
# needs: blood pg
# modes: dev release
cp -R "$PROBES/codegen/common/." .; . ./lib.sh
author=$(grep -n 'v\[n.to_u64()\]' geo/src/geo.blood | cut -d: -f1); with_server
is "exports the magic function, entry points, tombstone, and nothing else" "$(echo $EXPORTS | tr ' ' '\n' | sort)" "$(exported rt.so)"
is "of the extension's own: every function in the script, and the tombstone" "$( { sed -nE 's/^CREATE FUNCTION ([a-z_]+).*/\1/p' nodes.sql; echo geo_old_area; } | sort)" "$(exported rt.so | grep '^geo_')"
EXPORTS=; link_so open.so pgood.o wrappers.o entries.o test.o rt.a
says "control: without a list, bodies and the runtime show" "^(sql_geo_|blood_)" exported open.so

awk -f order.awk nodes.sql > install.sql
image; pg_up
printf "default_version = '1.0'\nmodule_pathname = '\$libdir/geo'\nrelocatable = true\n" > "$EXTDIR/geo.control"
{ echo '\echo Use "CREATE EXTENSION geo" to load this file. \quit'; cat install.sql; } > "$EXTDIR/geo--1.0.sql"
cp rt.so "$LIBDIR/geo$SUFFIX"
sql -a -f checks.sql | plain | grep -v "^LOCATION" > got
sed "s/@LINE@/$author/" expected > want
same "output" want got
sql -c 'create extension geo' >/dev/null
is "this major's branch" "$([ "$PG_MAJOR" -ge 17 ] && echo 17 || echo 16)" "$(sql -c 'select geo_branch()')"
if [ "$PG_MAJOR" -ge 18 ]; then
  is "the server reports the library's version" "geo|1.0" "$(sql -c 'load $$geo$$' -c "select module_name, version from pg_get_loaded_modules() where module_name = 'geo'" | tail -1)"
fi
no_crash
