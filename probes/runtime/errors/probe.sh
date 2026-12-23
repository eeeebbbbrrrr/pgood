# proves: RUNTIME-P2, P5, P6: errors cross a frame intact, a failure while saving one is contained, saved errors do not pile up
# needs: blood pg
# modes: dev release
. "$PROBES/runtime/common/build.sh"

OUT=$(q "select run('select 41 + 1')" "select run('select 1/0')" 'select defers()' 'select frame_state()')
is "a call that works" 42 "$(nth 1)"
is "an error keeps its SQLSTATE and text" "ERROR:  22012: division by zero" "$(nth 2)"
is "and its context and location" 'CONTEXT: SQL statement "select 1/0" LOCATION: int4div, int.c:N' "$(echo $(nth 3,4))"
is "defer ran, both times" 2 "$(nth 5)"
is "nothing left behind" "$CLEAN" "$(nth 6)"

OUT=$(q "select swallow('select 1/0')" 'select count(*) from t' 'select frame_state()')
is "an error dropped without a subtransaction is raised anyway" "ERROR:  22012: division by zero" "$(nth 1)"
is "and no call after it had an effect" "0 $CLEAN" "$(echo $(nth 4,5))"

# Blood calls SQL, which calls Blood, which fails: the inner frame dies in the jump.
OUT=$(q "select run('select run(''select run(''''select 1/0'''')'')')" 'select defers()' 'select frame_state()')
is "an error through three frames" "ERROR:  22012: division by zero" "$(nth 1)"
is "each of the three ran its defer" 3 "$(echo "$OUT" | tail -2 | head -1)"
is "nothing left behind by three frames" "$CLEAN" "$(echo "$OUT" | tail -1)"

# P2: running out of memory while copying the error
OUT=$(q "select break_rule('fail-while-saving')" "select run('select 1/0')" 'select defers()' 'select frame_state()' "select break_rule('')" "select run('select 7')")
is "P2: SQLSTATE survives a failure while saving" "ERROR:  22012: error detail was lost while the error was being saved" "$(nth 2)"
is "P2: defer ran, and the backend works" "1 $CLEAN 7" "$(echo $(echo "$OUT" | tail -4))"
OUT=$(q "select break_rule('fail-while-saving, no guard')" "select run('select 1/0')" 'select defers()')
is "control: without the nested guard the SQLSTATE is replaced" "ERROR:  XX000: simulated failure while copying" "$(nth 2)"
is "control: and defer is skipped" 0 "$(echo "$OUT" | tail -1)"

# P5: many recovered errors in one frame, then in many frames
set -- $(q "select many('select 1/0', 20000)")
is "P5: 20,000 errors recovered in one frame" 20000 "$1"
[ "$2" -lt 65536 ] && ok "P5: saved errors stay under 64 kB" || bad "P5: saved errors stay under 64 kB" "$2 bytes"; note "saved errors after 20000: $2 bytes"
set -- $(q "select break_rule('evict-by-reset')" "select many('select 1/0', 20000)")
[ "$2" -gt 1000000 ] && ok "control: freed with FreeErrorData they pile up" || bad "control: freed with FreeErrorData they pile up" "$*"; note "with FreeErrorData: $2 bytes"
is "P5: 20,000 frames leave nothing" "20000 $CLEAN" "$(echo $(q "select sum(split_part(many('select 1/0', i - i + 1), ' ', 1)::int) from generate_series(1, 20000) i" 'select frame_state()'))"

# An error that Blood holds while others arrive
is "one of four saved errors comes back whole" 'ERROR:  22P02: invalid input syntax for type integer: "x"' "$(q 'select first(4)' | head -1)"
is "an evicted one keeps its SQLSTATE" "ERROR:  22P02: error detail was lost while the error was being saved" "$(q 'select first(5)' | head -1)"
is "control: an id alone loses the SQLSTATE" "ERROR:  XX000: error detail was lost while the error was being saved" "$(q "select break_rule('return-state')" 'select first(5)' | sed -n 2p)"
is "nine failures in cleanup do not hide the error" 'ERROR:  22P02: invalid input syntax for type integer: "x"' "$(q 'select cleanups(9)' | head -1)"
is "control: with the newest error in charge, its text is evicted" "ERROR:  22P02: error detail was lost while the error was being saved" "$(q "select break_rule('first-error-stays')" 'select cleanups(9)' | sed -n 2p)"

# P6: text from Blood is never a format
M='bad point: %s 100%% %m %n'
OUT=$(q "select raise_it('$M')" 'select frame_state()')
is "P6: message, detail and hint are literal" "ERROR: 22P02: $M DETAIL: detail of $M HINT: hint of $M" "$(echo $(nth 1,3))"
is "P6: nothing left behind" "$CLEAN" "$(echo "$OUT" | tail -1)"
is "control: used as a format, the text changes" "ERROR:  22P02: 100%" "$(q "select break_rule('literal-text')" "select raise_it('100%%')" | sed -n 2p)"
no_crash
