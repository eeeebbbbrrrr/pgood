# proves: RUNTIME-P3, P4, P16: subtransactions undo, restore and survive errors, traps, commits and C code that leaves its own open
# needs: blood pg
# modes: dev release
. "$PROBES/runtime/common/build.sh"
rows="select 'rows ' || coalesce(string_agg(i::text, ',' order by i), 'none') from t"

is "P3: the inner failure undoes only its own row; owner and context are restored" \
  "22012 owner_moved=0 outside=0 rows 1,3 $CLEAN" "$(echo $(q "select nested('select 1/0')" "$rows" 'select frame_state()'))"
is "control: restoring the frame's owner is wrong inside a subtransaction" 1 "$(q "select break_rule('owner-per-level')" "select nested('select 1/0')" | grep -c owner_moved=1)"
q 'truncate t' > /dev/null
is "C code that left a subtransaction open is rolled back with ours" "1 rows none" "$(echo $(q 'select left_open()' "$rows"))"
OUT=$(q 'select dropped_inside()' "$rows" 'select frame_state()')
is "an error dropped inside the body fails the commit" "ERROR: 22012: division by zero rows none $CLEAN" "$(echo $(nth 1) $(echo "$OUT" | tail -2))"

is "P4: 2,000 traps in nested subtransactions, under PL/pgSQL" "2000 caught, top=0 level=1 holdoff=0/0 contexts=0 rows none" "$(echo $(q 'select traps(2000)' "$rows"))"

# P16, F4 in Blood
OUT=$(q 'call commit_then_trap(9)' 'select frame_state()')
is "P16: a trap in a subtransaction after COMMIT is an ordinary error" 1 "$(nth 1 | grep -c "XX000: Blood trap: .*bounds_check")"
is "P16: and the session works" "$CLEAN" "$(echo "$OUT" | tail -1)"
OUT=$(q "select break_rule('rollback-after-commit')" 'call commit_then_trap(9)' 'select 1' 'rollback')
is "control: if a changed transaction is not rolled back, ROLLBACK itself is fatal" 1 "$(echo "$OUT" | grep -c "FATAL: .*UserAbortTransactionBlock")"; note "that control says: $(echo "$OUT" | grep FATAL | head -1)"

OUT=$(q 'select under_lock()' 'select was_held()' 'select frame_state()')
is "a subtransaction is refused under a lock, which stays held" "ERROR: 55000: cannot start a subtransaction while a lock is held 1 $CLEAN" "$(echo $(nth 1) $(echo "$OUT" | tail -2))"
is "control: if it is allowed, its abort releases the lock" 0 "$(q "select break_rule('no-sub-under-lock')" 'select under_lock()' 'select was_held()' | tail -1)"
no_crash
OUT=$(q "select break_rule('rollback-to-level')" 'select left_open()')
[ "$(echo "$OUT" | tail -1)" != 1 ] && ok "control: rolling back one step leaves ours open" || bad "control: rolling back one step leaves ours open" "$OUT"
settle
OUT=$(q "select break_rule('rollback-on-leave')" 'select traps(1)')
[ "$(echo "$OUT" | grep -c 'level=1')" = 0 ] && ok "control: without the rollback on leave the transaction is damaged" || bad "control: without the rollback on leave the transaction is damaged" "$OUT"
