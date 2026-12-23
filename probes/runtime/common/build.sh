# Sourced by the probes in this area: builds rt.so from generated bindings, common/, src/*.blood and generated entry
# points, then starts a server. The only C that a person wrote is pgood.{h,c}, and test.c, which is test material.
. "$PROBES/bindings/common/common.sh"
C=$PROBES/runtime/common; HERE=$PWD
[ -x "$WORK/bindgen" ] || generator "$WORK/bindgen"; use_server "$PG_BIN"; FLAGS="$FLAGS -I$PWD/pgsys"
mkdir -p pgsys/src rt/src; cp "$PROBES"/bindings/common/gen/base/*.blood pgsys/src; cp "$PROBES"/bindings/common/gen/base/pgood.? pgsys
cat "$C/headers" $([ -f headers ] && echo headers) | umbrella > pgsys/all.h; cat "$C/rules" $([ -f rules ] && echo rules) > pgsys/rules
# `chains` lists the hooks whose chain a probe calls.
chains() { awk -v part="$1" -f "$PROBES/bindings/common/chains.awk" chains; }
[ -f chains ] && { chains header > pgsys/chains.h; chains rules >> pgsys/rules; chains blood > rt/src/chains.blood; }
# JOIN="CLAIMS MODULE": callbacks as the analyzer writes them, joined with these bindings (bindings/common/join.awk).
join() { awk -v part="$1" -v own="${OWN:-}" -f "$PROBES/bindings/common/join.awk" $JOIN $([ "$1" = blood ] && echo pgsys/src/*.blood); }
[ -z "${JOIN:-}" ] || { join header > pgsys/joined.h; join rules >> pgsys/rules; }
[ -f chains ] && echo '#include "chains.h"' > pgsys/after; [ -z "${JOIN:-}" ] || echo '#include "joined.h"' >> pgsys/after
cat "$C/constants" $([ -f constants ] && echo constants) > pgsys/all.constants
cc() { must clang $FLAGS -g0 -O2 -fPIC -ffunction-sections -c -o "$@"; }
# pgsys now has everything that the bindings depend on besides the server. Probes that ask for the same share them.
bind() { cp -R pgsys/. "$1"; (cd "$1"; FLAGS="$FLAGS -I$1"; resolve "$1"; [ -f after ] && cat after >> all.h; server_exports "$PG_BIN/postgres" > exports
  # The constants that are macros in this major. The others are enumerators, which bindgen sees by itself.
  clang $FLAGS -dM -E all.h | awk 'NR == FNR { want[$1]; next } $2 in want { print $2 }' all.constants - > constants
  must "$WORK/bindgen" "$1" "$INC" "$1/all.h" exports constants $FLAGS; cc wrappers.o shims.c); }
once "runtime-$(server_id "$PG_BIN")-$(digest pgsys)" bind; cp -R "$MADE/." pgsys
FLAGS="$FLAGS -ivfsoverlay $PWD/pgsys/overlay.yaml -idirafter $PWD/pgsys/missing"
# A switch for controls, in the test copy only.
broken='pub fn broken(rule: str) -> bool needs { std.Unsafe, Core } { c_text(Core.broken_rule().raw()) == rule }'
sed -i.bak -e 's/^pub extern service Core {/&\
    @c_symbol("probe_broken") fn broken_rule() -> std.ffi.MutPtr<u8>;/' -e 's/is_cancel(e) \&\& !is_cancel(now)/& \&\& !broken("cancel-replaces")/' -e 's/if is_cancel(waiting())/if !broken("cancel-stays") \&\& is_cancel(waiting())/' -e "\$ a\\
$broken" pgsys/src/error.blood; rm pgsys/src/error.blood.bak
sed -i.bak 's/"pgsys_\*"/"pgsys_*", "probe_*"/' pgsys/package.blood; rm pgsys/package.blood.bak
# MEMBERS: the probe's own packages, in the order of their dependencies. The last one holds the entry points.
echo "Workspace { members: [\"pgsys\", \"rt\"$(for m in ${MEMBERS:-}; do printf ', "%s"' "$m"; done)] }" > workspace.blood; LAST=${MEMBERS##* }; LAST=${LAST:-rt}
cp "$C/package.blood" rt; sed -i.bak "s/\"trap\"/\"trap\"$(for s in ${SYMBOLS:-}; do printf ', "%s"' $s; done)/" rt/package.blood; rm rt/package.blood.bak; cp "$C"/src/*.blood ${LIB:-} $(ls src/*.blood 2>/dev/null) rt/src; cp "$C/roots.blood" "$LAST/src"
# `statics` has lines `TYPE NAME`: memory that glue defines in C and Blood reads and writes.
[ -f statics ] && awk 'BEGIN { print "namespace rt\npub extern service Statics {" }
  { print "    @c_symbol(\"probe_" $2 "\") fn " $2 "() -> std.ffi.MutPtr<" $1 ">;" } END { print "}" }' statics > rt/src/statics.blood
[ -z "${JOIN:-}" ] || { join module > "$LAST/src/module.blood"; join blood > "$LAST/src/joined.blood" 2> joined.log; join c > joined.c; }
mv pgsys/wrappers.o .; cc pgood.o pgsys/pgood.c -DCopyErrorData=probe_copy; cc test.o "$C/test.c"
for f in ${EXTRA_C:-}; do cc "extra_$f.o" "$f"; done
[ "$OS" = darwin ] && STRIP=-Wl,-dead_strip
# library OUT   from the Blood sources as they are now. MODULE="name version" goes into the magic block.
library() { local f objects="pgood.o wrappers.o entries.o test.o"
  { [ -f chains ] || [ -n "${JOIN:-}" ] && echo '#include "all.h"'; awk -v module="${MODULE:-}" -f "$PROBES/bindings/common/entries.awk" "$LAST"/src/*.blood; } > entries.c
  [ -f statics ] && sed -E 's/^i/int/; s/^u/uint/; s/^f64/double/; s/ (.*)/ probe_\1;/' statics >> entries.c
  [ -f chains ] && chains memory >> entries.c
  [ -z "${JOIN:-}" ] || cat joined.c >> entries.c
  EXPORTS="Pg_magic_func $(sed -nE 's/^PG_FUNCTION_INFO_V1\((.*)\);/\1 pg_finfo_\1/p; s/^void (_PG_init)\(.*/\1/p; s/^PGDLLEXPORT void ([a-z_]+).*/\1/p' entries.c | tr '\n' ' ')"
  for f in ${EXTRA_C:-}; do objects="$objects extra_$f.o"; EXPORTS="$EXPORTS $(sed -nE 's/^PG_FUNCTION_INFO_V1\(([a-z_0-9]+)\).*/\1 pg_finfo_\1/p' "$f" | tr '\n' ' ')"; done
  blood_lib "$LAST" rt.a; cc entries.o entries.c; link_so "$1" $objects rt.a ${STRIP:-}; }
library rt.so
[ -z "${BUILD_ONLY:-}" ] || return 0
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
