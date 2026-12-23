# proves: RUNTIME-P3, P4, P16: subtransactions undo, restore and survive errors, traps, commits and C code that leaves its own open
# needs: blood pg
# modes: dev release
EXTRA_C=test.c; . "$PROBES/runtime/common/build.sh"
rows="select 'rows ' || coalesce(string_agg(i::text, ',' order by i), 'none') from t"

is "P3: the inner failure undoes only its own row; owner and context are restored" \
  "22012 moved_inside=false moved_outside=false rows 1,3 $CLEAN" "$(echo $(q "select nested('select 1/0')" "$rows" 'select frame_state()'))"
q 'truncate t' > /dev/null
is "C code that left a subtransaction open is rolled back with ours" "1 rows none" "$(echo $(q 'select left_open()' "$rows"))"
OUT=$(q 'select dropped_inside()' "$rows" 'select frame_state()')
is "an error dropped inside the body fails the commit" "ERROR: 22012: division by zero rows none $CLEAN" "$(echo $(nth 1) $(echo "$OUT" | tail -2))"

is "P4: 2,000 traps in nested subtransactions, under PL/pgSQL" "2000 caught, $CLEAN rows none" "$(echo $(q 'select traps(2000)' "$rows"))"

OUT=$(q 'call commit_then_trap(9)' 'select frame_state()')
is "P16: a trap in a subtransaction after COMMIT is an ordinary error" 1 "$(nth 1 | grep -c "XX000: Blood trap: .*bounds_check")"
is "P16: and the session works" "$CLEAN" "$(echo "$OUT" | tail -1)"
no_crash

OUT=$(q "select break_rule('rollback-to-level')" 'select left_open()')
[ "$(echo "$OUT" | tail -1)" != 1 ] && ok "control: rolling back one step leaves ours open" || bad "control: rolling back one step leaves ours open" "$OUT"
settle
OUT=$(q "select break_rule('rollback-after-trap')" 'select traps(1)')
[ "$(echo "$OUT" | grep -c 'level=1')" = 0 ] && ok "control: without the rollback after a trap, PL/pgSQL's transaction is damaged" || bad "control: without the rollback after a trap, PL/pgSQL's transaction is damaged" "$OUT"
