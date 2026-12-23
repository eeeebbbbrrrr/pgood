# proves: TOOLING-P1, A11: on Linux, a version script hides Blood's runtime, and comparing undefined symbols with the server finds a function that this major lacks, which the linker accepts
# needs: blood pg
# platforms: linux
# modes: dev release
blood_lib tiny tiny.a; shim wrap.o wrap.c; shim later.o later.c
# The flags of 06, section 6.4.
final() { local o=$1; shift; must clang -shared -fPIC "$@" -o "$o" -Wl,--exclude-libs,ALL -Wl,-Bsymbolic -Wl,--gc-sections -Wl,-z,relro -Wl,-z,now -Wl,--build-id; }
printf '{ global: Pg_magic_func; pg_finfo_tiny; tiny; local: *; };\n' > exports.map
printf '{ global: Pg_magic_func; pg_finfo_later; later; local: *; };\n' > later.map

final tiny.so wrap.o tiny.a -Wl,--version-script=exports.map
printf '%s\n' Pg_magic_func pg_finfo_tiny tiny | sort > want; exported tiny.so > got; same "exports are exactly the list" want got
clang -shared -fPIC wrap.o tiny.a -o open.so; exported open.so > open.txt
[ "$(grep -c . open.txt)" -gt 3 ] && has "control: with plain flags, Blood's runtime is exported" "blood" open.txt || bad "control: with plain flags, Blood's runtime is exported" "$(cat open.txt)"
note "plain flags export $(grep -c . open.txt) symbols"
is "nothing is missing" "" "$(missing tiny.so)"

final later.so later.o -Wl,--version-script=later.map; ok "control: the linker accepts a function this server may lack"
if [ "$PG_MAJOR" -ge 17 ]; then w=; else w=read_stream_begin_relation; fi
is "comparing with the server finds it, before 17 only" "$w" "$(missing later.so)"

pg_up; sql -c "create function tiny(int) returns int as '$PWD/tiny.so' language c" > out; is "the library runs" 43 "$(sql -c 'select tiny(21)')"
sql -c "create function later() returns bool as '$PWD/later.so' language c" > out
if [ "$PG_MAJOR" -ge 17 ]; then is "17 and later load it" t "$(sql -c 'select later()')"; else has "earlier servers refuse to load it" "undefined symbol: read_stream_begin_relation" out; fi; no_crash
