# proves: RUNTIME-P9 (cancel), R17, F3: a cancel or timeout ends every loop an author can write with interrupt checks, and nobody can catch it by accident
# needs: blood pg
. "$PROBES/runtime/common/build.sh"
LIMIT=3000; T=200

# try KIND [RULE]   runs a loop under statement_timeout; sets R (outcome) and MS (time after the timeout)
try() { set -- $(q "select break_rule('${2:-}')" "set statement_timeout = $T" "select outcome('$1', $LIMIT)" 'reset statement_timeout' 'select frame_state()'); STATE=${*: -4}
  MS=$(echo "$*" | grep -oE '[0-9]+ top=' | tr -dc 0-9); R=$(echo "$*" | sed -E 's/ [0-9]+ top=.*//'); MS=$((MS - T)); }
canceled() { try "$1"; is "$2" "canceled $CLEAN" "$R $STATE"
  [ "$MS" -lt 1000 ] && ok "  within a second" || bad "  within a second" "$MS ms"; LATE="${LATE:-} $1=$MS"; }

canceled compute     "a loop that only checks"
canceled rows        "a loop that recovers from every error"
canceled careless    "a loop that drops the cancel without a subtransaction"
canceled aborted     "a frame that an earlier error already aborted"
canceled bad_cleanup "cleanup that fails after the cancel"
canceled translated  "a cancel reported as another error"
canceled trapped     "a trap while handling the cancel"
canceled in_sql      "a cancel inside SPI"
canceled through_sql "a cancel in a nested frame, under PL/pgSQL"
canceled held        "after an error with interrupts held"
try slow; is "a slow loop that drops the cancel" "canceled $CLEAN" "$R $STATE"
[ "$MS" -lt 2000 ] && ok "  within two seconds" || bad "  within two seconds" "$MS ms"; LATE="$LATE slow=$MS"
note "ms from statement_timeout to the error:$LATE"
try any; is "subxact_any recovers from a cancel, even one an inner subxact saw" "finished $CLEAN" "$R $STATE"

# Each rule in turn is needed.
swallowed() { try "$1" "$2"; is "control: $3" "$4" "$R"; }
late() { try "$1" "$2"; [ "$MS" -gt 2000 ] && ok "control: $3, $MS ms" || bad "control: $3" "$R after $MS ms"; }
swallowed rows        sticky             "if subxact clears a cancel, the loop runs to its own limit" finished
late rows     patience         "if refusals never end, the loop outlives the cancel"
late slow     patience         "and so does the slow one"
late careless check-sees-abort "if the fast path ignores the mark, the same"
late aborted  refuse-checks    "if an aborted frame does not look, the cancel waits for it to end"
swallowed bad_cleanup first-error-stays  "if a later error takes over, the cancel is lost" finished
swallowed translated  cancel-wins        "if the returned error wins, PL/pgSQL catches it" "caught by others"
swallowed trapped     cancel-wins        "if the trap wins, PL/pgSQL catches it" "caught by others"
swallowed any         sticky-moves-out   "if the mark goes to level 0, subxact_any cannot clear it" canceled

# From another session: cancel and terminate, against the two loops that never give up on their own.
from_outside() { local p t0
  sql -c "select 'mark', loop('$1', 60000)" > out 2>&1 & p=$!
  for i in $(seq 100); do sleep 0.1; [ "$(sql -c "select count(*) from pg_stat_activity where query like 'select ''mark''%' and state = 'active'")" = 1 ] && break; done
  sleep 0.3; t0=$(sql -c 'select (extract(epoch from clock_timestamp()) * 1000)::bigint')
  sql -c "select $2(pid) from pg_stat_activity where query like 'select ''mark''%'" > /dev/null; wait $p
  is "$2 stops '$1'" yes "$(grep -q "$3" out && echo yes || cat out)"
  note "$2 '$1': $(($(sql -c 'select (extract(epoch from clock_timestamp()) * 1000)::bigint') - t0)) ms, two psql starts included"; }
for l in rows careless aborted; do
  from_outside $l pg_cancel_backend "due to user request"
  from_outside $l pg_terminate_backend "terminating connection due to administrator command"
done
no_crash

# Last, because it kills a server with assertions: a defer that resumes interrupts after errfinish zeroed the count.
try held restore-holdoff
if [ "$ASSERTS" = on ]; then is "control: without restoring the count, the assertion fails" 1 "$(grep -c 'TRAP:.*InterruptHoldoffCount' "$WORK/pg.log")"
else is "control: without restoring the count, no cancel ever arrives" finished "$R"; fi
