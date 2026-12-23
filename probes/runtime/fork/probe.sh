# proves: RUNTIME-P1: Blood that ran, allocated, failed and trapped in the postmaster works in the backends it forks
# needs: blood pg
# modes: dev release
mkdir -p src; cp "$PROBES"/runtime/state/src/state.blood src
PRELOAD=yes; . "$PROBES/runtime/common/build.sh"
is "in the postmaster: a trap and a caught error, at nest level 0" "preloaded=true trapped=XX000 caught at level 0=XX000" "$(q 'select postmaster()')"
is "a backend continues from the postmaster's state" "2 4 7" "$(echo $(q 'select add(0) - 1' 'select add(1) - 1' 'select add(2) - 1'))"
is "another backend has its own copy" "2" "$(q 'select add(0) - 1')"
OUT=$(q "select run('select 42')" "select run('select 1/0')" 'select trap(9)' 'select trap(1)' 'select add(0) - 1' 'select frame_state()')
is "errors and traps in a backend after all that" "42 1 1 2 2 $CLEAN" "$(echo $(nth 1) $(echo "$OUT" | grep -c 22012) $(echo "$OUT" | grep -c 'XX000: Blood trap') $(echo "$OUT" | tail -3))"
# Twenty at once, each with its own memory after the fork.
for i in $(seq 20); do sql -c "select sum(add(1)) from generate_series(1, 1000)" > out$i & done; wait $(jobs -p)
is "twenty backends at once agree" "20 1003000" "$(cat out* | sort | uniq -c | awk '{print $1, $2}')"
no_crash
