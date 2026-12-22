# proves: CODEGEN-P15 (SQL-only constructs): the ordered script installs on every major; claims of 04, sections 7 to 9, about names, control files and shells
# needs: blood pg
cp "$PROBES"/codegen/common/{order.awk,nodes.sql,lib.sh} .; . ./lib.sh
order() { awk -f order.awk "$@"; }
# shuffle FILE SEED   the same nodes in another order
shuffle() { awk -v seed="$2" 'BEGIN {srand(seed)} /^--@/ {n++} n {t[n] = t[n] $0 "\n"} END {for (i = n; i > 1; i--) {j = int(rand() * i) + 1; x = t[i]; t[i] = t[j]; t[j] = x} for (i = 1; i <= n; i++) printf "%s", t[i]}' "$1"; }
for f in graph.sql nodes.sql; do
  order $f > want; n=0; d=0
  for seed in 1 2 3 4 5 6 7 8 9 10; do shuffle $f $seed > s; cmp -s s $f || d=$((d+1)); order s | cmp -s want - && n=$((n+1)); done
  is "$f: ten shuffles, one order" "10 of 10" "$n of $d"
done
printf -- '--@ function a : custom b\nx;\n--@ custom b : function a\ny;\n--@ enum c\nz;\n' > cycle.sql
order cycle.sql > /dev/null 2> cycle.txt && bad "a cycle is an error"
is "a cycle is an error that names its members only" "cycle: function a,cycle: custom b" "$(paste -s -d , cycle.txt)"
# With a type as one node, the type and its I/O functions need each other.
sed -e '/^--@ typeshell/d' -e 's/typeshell geo_point/typedef geo_point/g' -e 's/typedef geo_point; function/function/' nodes.sql > whole.sql
rejects "control: without the shell node, a type is a cycle" "cycle: typedef geo_point" awk -f order.awk whole.sql

image; pg_up
ext() { printf "$2" > "$EXTDIR/$1.control"; cat > "$EXTDIR/$1--1.0.sql"; }     # ext NAME CONTROL < script
create() { sql -c "drop extension if exists $1 cascade" -c "create extension $1" | grep -v NOTICE; }
order graph.sql | ext parts "default_version = '1.0'\nrelocatable = false\n"
says "every construct installs in the tool's order" "^CREATE EXTENSION" create parts
is "and works" "a_label|50|(1,x)|t|7|6|t" "$(sql -c "select *, 'other'::mood::int, (select total(i) from generate_series(1,3) i), 3 operator(side.===) 3 from everything")"
is "moving aggregate" "1,3,5" "$(sql -c 'select string_agg(t::text, $$,$$) from (select total(i) over (order by i rows 1 preceding) t from generate_series(1,3) i) s')"
is "the search path of a definer function is the extension's schema" "{\"search_path=public, pg_temp\"}" "$(sql -c "select proconfig from pg_proc where proname = 'guarded'")"
order -v edges=0 nodes.sql | ext parts0 "default_version = '1.0'\nmodule_pathname = 'nowhere'\n"
sql -c 'drop extension parts' > /dev/null
says "control: kinds alone are not an order" "function geo_point_in\(cstring\) does not exist" create parts0

# Shell operators: Postgres accepts a commutator nobody defines.
echo "create function lt(int4, int4) returns bool immutable language internal as 'int4lt'; create operator <<< (function = lt, leftarg = int4, rightarg = int4, commutator = >>>);" | ext half "default_version = '1.0'\nrelocatable = true\n"
says "an undefined commutator is accepted" "^CREATE EXTENSION" create half
is "and leaves a shell operator" ">>>" "$(sql -c 'select oprname from pg_operator where oprcode = 0')"
sql -c 'drop extension half' >/dev/null
note "shell operators left after DROP EXTENSION: $(sql -c 'select count(*) from pg_operator where oprcode = 0')"

long=$(printf 'n%.0s' $(seq 70))
says "a long name is cut to 63 bytes with a notice only" "^63$" sql -c "create function $long() returns int language sql as 'select 1'" -c "select length(proname) from pg_proc where proname like 'nnn%'"

# Control files and tokens
echo 'select 1;' | ext plain1 "default_version = '1.0'\nno_relocate = 'x'\n"
if [ "$PG_MAJOR" -ge 16 ]; then says "no_relocate is accepted" "^CREATE EXTENSION" create plain1
else says "no_relocate is refused" "unrecognized parameter .no_relocate." create plain1; fi
echo 'create type t as (a int4);' | ext base1 "default_version = '1.0'\nrelocatable = true\n"
sql -c 'create schema lib' -c 'create extension base1 schema lib' > /dev/null
echo 'create function f(@extschema:base1@.t) returns int4 language sql as $$select 1$$;' | ext user1 "default_version = '1.0'\nrequires = 'base1'\n"
if [ "$PG_MAJOR" -ge 16 ]; then says "@extschema:name@ is replaced" "^CREATE EXTENSION" create user1
else says "@extschema:name@ is not replaced" "syntax error at or near .@" create user1; fi
echo 'create function f(t) returns int4 language sql as $$select 1$$;' | ext user2 "default_version = '1.0'\nrequires = 'base1'\n"
sql -c "drop extension if exists user1" >/dev/null
says "an unqualified type of a required extension is found" "^CREATE EXTENSION" create user2
echo "create function g() returns text language sql as 'select ''@extschema@''';" | ext reloc "default_version = '1.0'\nrelocatable = true\n"
create reloc > /dev/null
is "@extschema@ is left alone when relocatable" "@extschema@" "$(sql -c 'select g()')"
echo 'create schema mine; create function mine.h() returns int4 language sql as $$select 1$$;' | ext moved "default_version = '1.0'\nrelocatable = true\n"
note "a relocatable extension with its own schema: $(create moved | tail -1); then SET SCHEMA: $(sql -c 'alter extension moved set schema lib' | head -1)"
no_crash
