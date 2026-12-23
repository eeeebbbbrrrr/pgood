# proves: TOOLING-R11: from Postgres 18, an extension loads from a directory outside the install, named by two settings
# needs: pg
# servers: 18 19
mkdir -p mine/extension mine/lib
cat > hello.c <<'C'
#include "postgres.h"
#include "fmgr.h"
PG_MODULE_MAGIC;
PG_FUNCTION_INFO_V1(pgood_hello); Datum pgood_hello(PG_FUNCTION_ARGS) { PG_RETURN_INT32(42); }
C
shim hello.o hello.c; link_so mine/lib/pgood_hello.so hello.o
sfx=$(sed -n 's/^DLSUFFIX = //p' "$(dirname "$("$PG_BIN/pg_config" --pgxs)")/../Makefile.global"); [ "$sfx" = .so ] || mv mine/lib/pgood_hello.so "mine/lib/pgood_hello$sfx"
# "$libdir/" in module_pathname would name the install and nothing else, so the control file has the bare name.
printf "default_version = '1'\nmodule_pathname = 'pgood_hello'\n" > mine/extension/pgood_hello.control
echo "create function pgood_hello() returns int as 'MODULE_PATHNAME' language c;" > mine/extension/pgood_hello--1.sql
pg_up "extension_control_path = '\$system:$PWD/mine'" "dynamic_library_path = '\$libdir:$PWD/mine/lib'"
sql -c 'create extension pgood_hello' > out; is "it installs and runs" 42 "$(sql -c 'select pgood_hello()')"
is "the server lists it" pgood_hello "$(sql -c "select name from pg_available_extensions where name = 'pgood_hello'")"
sql -c 'drop extension pgood_hello' > out
sql -c "set extension_control_path = '\$system'" -c 'create extension pgood_hello' > out; has "control: not without extension_control_path" 'extension "pgood_hello" is not available' out
sql -c "set dynamic_library_path = '\$libdir'" -c 'create extension pgood_hello' > out; has "control: nor without dynamic_library_path" 'could not access file "pgood_hello"' out
no_crash
