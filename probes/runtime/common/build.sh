# Sourced by the probes in this area: builds rt.so from common/, src/*.blood and wrap.c, then starts a server.
C=$PROBES/runtime/common; cp "$C/package.blood" "$C/frame.h" "$C/frame.c" .; mkdir -p src; cp "$C/src/rt.blood" src
FNS="frame_state break_rule $(sed -nE 's/^F\(([a-z_0-9]+)\).*/\1/p' wrap.c)"
EXPORTS="Pg_magic_func $(for f in $FNS; do printf '%s pg_finfo_%s ' $f $f; done)$(grep -q '^_PG_init' wrap.c && echo _PG_init)"
blood_lib . rt.a; shim frame.o frame.c; shim wrap.o wrap.c
if [ -n "${EXTRA_C:-}" ]; then shim extra.o "$EXTRA_C"; EXPORTS="$EXPORTS $(sed -nE 's/^PG_FUNCTION_INFO_V1\(([a-z_]+)\).*/\1 pg_finfo_\1/p' "$EXTRA_C" | tr '\n' ' ')"; fi
link_so rt.so frame.o wrap.o $([ -f extra.o ] && echo extra.o) rt.a
case $PRELOAD in ?*) pg_up "shared_preload_libraries='$PWD/rt.so'" ;; *) pg_up ;; esac
cat > common.sql <<'Q'
create function frame_state() returns text language c as :'so';
create function break_rule(text) returns void language c as :'so';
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
