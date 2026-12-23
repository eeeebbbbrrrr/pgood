# Sourced by the probes in this area: builds rt.so from generated bindings, common/, src/*.blood and generated entry
# points, then starts a server. The only C that a person wrote is pgood.{h,c}, and test.c, which is test material.
. "$PROBES/bindings/common/common.sh"
C=$PROBES/runtime/common; HERE=$PWD
generator "$WORK/bindgen"; use_server "$PG_BIN"; FLAGS="$FLAGS -I$PWD/pgsys"
mkdir -p pgsys/src rt/src; cp "$PROBES"/bindings/common/gen/base/*.blood pgsys/src; cp "$PROBES"/bindings/common/gen/base/pgood.? pgsys
umbrella < "$C/headers" > pgsys/all.h; cat "$C/rules" $([ -f rules ] && echo rules) > pgsys/rules
resolve "$PWD/pgsys"; server_exports "$PG_BIN/postgres" > pgsys/exports
# The constants that are macros in this major. The others are enumerators, which bindgen sees by itself.
clang $FLAGS -dM -E pgsys/all.h | awk 'NR == FNR { want[$1]; next } $2 in want { print $2 }' "$C/constants" - > pgsys/constants
must "$WORK/bindgen" "$PWD/pgsys" "$INC" "$PWD/pgsys/all.h" pgsys/exports pgsys/constants $FLAGS
# A switch for controls, in the test copy only.
broken='pub fn broken(rule: str) -> bool needs { std.Unsafe, Core } { c_text(Core.broken_rule().raw()) == rule }'
sed -i.bak -e 's/^pub extern service Core {/&\
    @c_symbol("probe_broken") fn broken_rule() -> std.ffi.MutPtr<u8>;/' -e 's/uncatchable(e) \&\& !uncatchable(now)/& \&\& !broken("cancel-replaces")/' -e "\$ a\\
$broken" pgsys/src/error.blood; rm pgsys/src/error.blood.bak
sed -i.bak 's/"pgsys_\*"/"pgsys_*", "probe_*"/' pgsys/package.blood; rm pgsys/package.blood.bak
echo 'Workspace { members: ["pgsys", "rt"] }' > workspace.blood
cp "$C/package.blood" rt; cp "$C"/src/*.blood src/*.blood rt/src
awk -f "$PROBES/bindings/common/entries.awk" rt/src/*.blood > entries.c
FNS=$(sed -nE 's/^PG_FUNCTION_INFO_V1\((.*)\);/\1/p' entries.c) 
EXPORTS="Pg_magic_func $(for f in $FNS; do printf '%s pg_finfo_%s ' $f $f; done)$(sed -nE 's/^void (_PG_init)\(.*/\1/p; s/^PGDLLEXPORT void ([a-z_]+).*/\1/p' entries.c | tr '\n' ' ')"
cc() { must clang $FLAGS -g0 -O2 -fPIC -ffunction-sections -c -o "$@"; }
blood_lib rt rt.a; cc wrappers.o pgsys/shims.c; cc entries.o entries.c; cc pgood.o pgsys/pgood.c -DCopyErrorData=probe_copy; cc test.o "$C/test.c"
OBJECTS="wrappers.o entries.o test.o"
for f in ${EXTRA_C:-}; do cc "extra_$f.o" "$f"; OBJECTS="$OBJECTS extra_$f.o"; EXPORTS="$EXPORTS $(sed -nE 's/^PG_FUNCTION_INFO_V1\(([a-z_0-9]+)\).*/\1 pg_finfo_\1/p' "$f" | tr '\n' ' ')"; done
[ "$OS" = darwin ] && STRIP=-Wl,-dead_strip; link_so rt.so pgood.o $OBJECTS rt.a ${STRIP:-}
[ -z "${PRELOAD:-}" ] || SETTINGS="shared_preload_libraries='$PWD/rt.so'"; pg_up ${SETTINGS:+"$SETTINGS"}
cat > common.sql <<'Q'
create function frame_state() returns text language c as :'so';
create function break_rule(text) returns void language c as :'so';
create function defers() returns int language c as :'so';
Q
must sql -v ON_ERROR_STOP=1 -v so="$PWD/rt.so" -f common.sql -f fns.sql
# q 'SQL'..  one session; every statement's output on its own line
q() { local s a=(); for s in "$@"; do a+=(-c "$s"); done; sql -q -v VERBOSITY=verbose "${a[@]}" | plain; }
# line N of the output of the last q saved in $OUT
nth() { echo "$OUT" | sed -n "$1p"; }
CLEAN="top=0 level=1 holdoff=0/0 contexts=0"     # what frame_state() says when nothing was left behind
ASSERTS=$(sql -c 'show debug_assertions')
# After a control that kills a backend: wait until the server answers again.
settle() { local i; for i in $(seq 100); do [ "$(sql -c 'select 1')" = 1 ] && return; sleep 0.1; done; bad "the server came back"; }
