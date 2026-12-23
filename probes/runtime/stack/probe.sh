# proves: RUNTIME-P9 (stack), H4, H5: checked recursion ends in 54001; unchecked recursion and huge locals still crash
# needs: blood pg
. "$PROBES/runtime/common/build.sh"
E54='ERROR:  54001: stack depth limit exceeded'

is "a hundred levels are no problem" 1 "$(q 'select deep(100, true)' | grep -cE '^[0-9]+$')"
OUT=$(q 'select deep(100000000, true)' 'select frame_state()')
is "P9: endless recursion that checks is 54001" "$E54 $CLEAN" "$(nth 1) $(echo "$OUT" | tail -1)"
OUT=$(q 'select through_sql(1)' 'select defers_missing()' 'select frame_state()')
is "endless recursion through SQL is 54001, by the wrapper's own check" "$E54 $CLEAN" "$(nth 1) $(echo "$OUT" | tail -1)"
# The deepest call may have failed in the wrapper, before Blood ran.
case $(echo "$OUT" | tail -2 | head -1) in 0|1) ok "every level ran its defer" ;; *) bad "every level ran its defer" "$OUT" ;; esac
no_crash

q 'select deep(100000000, false)' > /dev/null
is "control: recursion that does not check kills the backend" 1 "$(crashes)"
settle
q "set max_stack_depth = '7MB'" 'select wide(20)' > out
if grep -q 'invalid value for parameter' out; then note "H4 not tried: this system's stack limit is below 8 MB"
else is "H4, a known hole: a 4 MiB local steps over the margin and kills it too" 2 "$(crashes)"; fi
