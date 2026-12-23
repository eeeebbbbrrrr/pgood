# proves: RUNTIME-P1: Blood that ran, allocated, failed and trapped in the postmaster works in the backends it forks
# needs: blood pg
# modes: dev release
cp "$PROBES"/runtime/state/state.h .; mkdir -p src; cp "$PROBES"/runtime/state/src/state.blood src
PRELOAD=yes; . "$PROBES/runtime/common/build.sh"
is "in the postmaster: a trap and a caught error, at nest level 0" "preloaded=1 trapped=1 aborted=1 level=0" "$(q 'select postmaster()')"
is "a backend continues from the postmaster's state" "2 4 7" "$(echo $(q 'select add(0) - 1' 'select add(1) - 1' 'select add(2) - 1'))"
is "another backend has its own copy" "2" "$(q 'select add(0) - 1')"
OUT=$(q "select run('select 42')" "select run('select 1/0')" 'select trap(9)' 'select trap(1)' 'select add(0) - 1' 'select frame_state()')
is "errors and traps in a backend after all that" "42 1 1 0 2 $CLEAN" "$(echo $(nth 1) $(echo "$OUT" | grep -c 22012) $(echo "$OUT" | grep -c 'XX000: Blood trap') $(echo "$OUT" | tail -3))"
# Twenty at once, each with its own memory after the fork.
for i in $(seq 20); do sql -c "select sum(add(1)) from generate_series(1, 1000)" > r$i & done; wait $(jobs -p)
is "twenty backends at once agree" "20 1003000" "$(cat r? r?? | sort | uniq -c | awk '{print $1, $2}')"
no_crash
is "control: a level used as the flag would be 0 here, and lose the error" 0 "$(q 'select postmaster()' | sed 's/.*level=//')"
