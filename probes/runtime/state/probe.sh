# proves: RUNTIME-P7: Blood state lives across calls and dies with its memory context; a trap inside a std.hot box strands it; a callback never raises
# needs: blood pg
# modes: dev release
. "$PROBES/runtime/common/build.sh"
is "P7: three calls share one state, dropped at the end of the query" "2,4,6 made=1 dropped=1 stranded=0" \
  "$(echo $(q "select string_agg(state(1)::text, ',') from generate_series(1, 3)" 'select counts()'))"
is "two call sites have two states" "4|4 made=2 dropped=2 stranded=0" \
  "$(echo $(q 'select max(a), max(b) from (select state(1) a, state(1) b from generate_series(1, 2)) x' 'select counts()'))"
OUT=$(q 'select state(1) + 1/(i-2) from generate_series(1, 3) i' 'select counts()')
is "an error in the query still drops it" "ERROR:  22012: division by zero made=1 dropped=1 stranded=0" "$(nth 1) $(echo "$OUT" | tail -1)"
# The query cancels itself once the state exists, so a busy machine cannot be too slow for it.
OUT=$(q 'select state(1), pg_cancel_backend(pg_backend_pid()), pg_sleep(60)' 'select counts()')
is "a cancel does too" "ERROR:  57014: canceling statement due to user request made=1 dropped=1 stranded=0" "$(nth 1) $(echo "$OUT" | tail -1)"
is "2,000 queries, 2,000 drops" "made=2000 dropped=2000 stranded=0" \
  "$(q 'do $$ begin for i in 1..2000 loop execute format($q$select state(1), %s$q$, i); end loop; end $$' 'select counts()' | tail -1)"
# The reason 02 section 6.4 rejects std.hot for this.
is "P7: after a trap inside, the box is refused and can never be freed" "before=2 trapped=1 after=-1 made=1 dropped=0 stranded=1" "$(echo $(q 'select reuse()' 'select counts()'))"
OUT=$(q 'select bad_callbacks()' 'select frame_state()')
seen() { echo "$(echo "$OUT" | grep -cE '^WARNING: .*Blood trap') $(echo "$OUT" | grep -c '^WARNING: .*cleanup failed too') $(echo "$OUT" | grep -c '^ERROR: .*division by zero') $(echo "$OUT" | tail -1)"; }
is "P15: a callback that traps, and one that fails, give a WARNING each, and the statement succeeds" "1 1 0 $CLEAN" "$(seen)"
OUT=$(q 'select bad_callbacks() + 1/(i-1) from generate_series(1, 3) i' 'select frame_state()')
is "P15: the same while a transaction aborts" "1 1 1 $CLEAN" "$(seen)"
twice() { echo "$OUT" | grep -c "^$1: .*Blood trapped, and again while that was reported"; }
OUT=$(q "select break_rule('trap-again')" 'select bad_callbacks()' 'select state(9)' 'select frame_state()')
is "P15: a callback that traps again while its trap is reported gives a WARNING too, and the next one in a function is an ERROR" "1 1 1 $CLEAN" "$(twice WARNING) $(echo "$OUT" | grep -c '^WARNING: .*cleanup failed too') $(twice ERROR) $(echo "$OUT" | tail -1)"
OUT=$(q "select break_rule('trap-in-report')" 'select bad_callbacks()' 'select frame_state()')
is "P15: a trap in the code that writes the WARNING ends there" "1 1 0 $CLEAN" "$(seen)"
no_crash
