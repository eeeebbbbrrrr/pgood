# proves: TOOLING-R6, TOOLING-P4 (on Debian), T4: a relocated image of a Postgres install runs a server with an extension that exists only in the image, and the install is not written to
# needs: pg
. "$PROBES/tooling/common/image.sh"
touch before; w=$(cd "$WORK" && pwd -P); image "$PG_BIN" "$w/image"
note "image: $(($(du -sk "$w/image" | cut -f1) / 1024)) MB on disk; bin is ${IMG_BIN#"$w/"}, lib is ${IMG_LIB#"$w/"}"
sfx=$(sed -n 's/^DLSUFFIX = //p' "$(dirname "$("$PG_BIN/pg_config" --pgxs)")/../Makefile.global")
note "library suffix, from Makefile.global: $sfx"
shim hello.o hello.c; link_so "$IMG_LIB/pgood_hello$sfx" hello.o
printf "default_version = '1'\nmodule_pathname = '\$libdir/pgood_hello'\n" > "$IMG_EXT/pgood_hello.control"
echo "create function pgood_hello() returns int as 'MODULE_PATHNAME' language c;" > "$IMG_EXT/pgood_hello--1.sql"

real=$PG_BIN; cp "$real/psql" "$IMG_BIN/psql" 2>/dev/null; PG_BIN=$IMG_BIN; pg_up
is "the server runs from the image" "$IMG_LIB" "$(sql -c "select setting from pg_config() where name = 'PKGLIBDIR'")"
sql -c 'create extension pgood_hello' > out; is "an extension that exists only there" 42 "$(sql -c 'select pgood_hello()')"
if [ -e "$IMG_EXT/pg_stat_statements.control" ]; then sql -c "load 'pg_stat_statements'" -c 'create extension pg_stat_statements' > out; is "one that the install has, through links" "LOAD
CREATE EXTENSION" "$(cat out)"; else note "no contrib here"; fi
no_crash; pg_down fast

# Postgres resolves links to find itself, so a linked program looks in the install.
rm "$IMG_BIN/postgres"; ln -s "$real/postgres" "$IMG_BIN/postgres"
"$IMG_BIN/postgres" -D "$PGD" > linked.log 2>&1 & p=$!; i=0; while [ $i -lt 100 ] && ! sql -c 'select 1' > /dev/null; do sleep 0.1; i=$((i+1)); done
is "control: with a link in place of the program, the image is ignored" "$("$real/pg_config" --pkglibdir)" "$(sql -c "select setting from pg_config() where name = 'PKGLIBDIR'")"
has "control: and the extension is not found" "pgood_hello" /dev/stdin <<X
$(sql -c 'drop extension pgood_hello' -c 'create extension pgood_hello' | grep -i 'could not\|not available')
X
kill -INT $p; wait $p
is "the install was not written to" "" "$(find "$("$real/pg_config" --pkglibdir)" "$("$real/pg_config" --sharedir)" "$real" -newer before 2>/dev/null)"
