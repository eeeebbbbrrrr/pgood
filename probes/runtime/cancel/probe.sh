# proves: RUNTIME-P9 (cancel), R17, F3: a cancel or timeout is raised in the end, whatever the author does with it, and ends every loop that names what it skips
# needs: blood pg
. "$PROBES/runtime/common/build.sh"
LIMIT=3000; T=200

# try KIND [RULE]   runs a loop under statement_timeout; sets R (outcome) and MS (time after the timeout)
try() { set -- $(q "select break_rule('${2:-}')" "set statement_timeout = $T" "select outcome('$1', $LIMIT)" 'reset statement_timeout' 'select frame_state()'); STATE=${*: -4}
  MS=$(echo "$*" | grep -oE '[0-9]+ top=' | tr -dc 0-9); R=$(echo "$*" | sed -E 's/ [0-9]+ top=.*//'); MS=$((MS - T)); }
canceled() { try "$1"; is "$2" "canceled $CLEAN" "$R $STATE"
  [ "$MS" -lt 1000 ] && ok "  within a second" || bad "  within a second" "$MS ms"; LATE="${LATE:-} $1=$MS"; }

canceled compute     "a loop that only checks"
canceled rows        "a loop that skips bad rows"
canceled after_error "a call in which an earlier error is waiting already"
canceled bad_cleanup "cleanup that fails after the cancel"
canceled translated  "a cancel reported as another error"
canceled trapped     "a trap while handling the cancel"
canceled in_sql      "a cancel inside SPI"
canceled through_sql "a cancel in a nested call, under PL/pgSQL"
canceled held        "after an error with interrupts held"
note "ms from statement_timeout to the error:$LATE"
try careless; is "a loop that drops everything with '_' runs to its own end, and then the cancel is raised" "canceled $CLEAN" "$R $STATE"
try any; is "subxact_any recovers from a cancel, even one an inner subxact saw" "finished $CLEAN" "$R $STATE"

# Each rule in turn is needed.
swallowed() { try "$1" "$2"; is "control: $3" "$4" "$R"; }
swallowed rows        cancel-stays     "if subxact clears a cancel, the loop runs to its own limit" finished
swallowed after_error cancel-replaces  "if the first error always stays, PL/pgSQL catches it" "caught by others"
swallowed translated  cancel-wins      "if the returned error wins, PL/pgSQL catches it" "caught by others"
swallowed trapped     cancel-wins      "if the trap wins, PL/pgSQL catches it" "caught by others"

# From another session: cancel and terminate, against loops that never give up on their own.
from_outside() { local p t0
  sql -c "select 'mark', loop('$1', 60000)" > out 2>&1 & p=$!
  for i in $(seq 100); do sleep 0.1; [ "$(sql -c "select count(*) from pg_stat_activity where query like 'select ''mark''%' and state = 'active'")" = 1 ] && break; done
  sleep 0.3; t0=$(sql -c 'select (extract(epoch from clock_timestamp()) * 1000)::bigint')
  sql -c "select $2(pid) from pg_stat_activity where query like 'select ''mark''%'" > /dev/null; wait $p
  is "$2 stops '$1'" yes "$(grep -q "$3" out && echo yes || cat out)"
  note "$2 '$1': $(($(sql -c 'select (extract(epoch from clock_timestamp()) * 1000)::bigint') - t0)) ms, two psql starts included"; }
from_outside rows pg_cancel_backend "due to user request"
from_outside rows pg_terminate_backend "terminating connection due to administrator command"
from_outside careless "pg_cancel_backend(pid), pg_sleep(0.3), pg_terminate_backend" "terminating connection due to administrator command"
no_crash

# Last, because it kills a server with assertions: errfinish zeroed the count, and a defer lowers it again.
try held skip-releases
if [ "$ASSERTS" = on ]; then is "control: if a release runs after an error, an assertion fails" 1 "$(grep -c 'TRAP:.*InterruptHoldoffCount' "$WORK/pg.log")"
else is "control: if a release runs after an error, no cancel ever arrives" finished "$R"; fi
