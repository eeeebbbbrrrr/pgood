# proves: API-P2: a chained hook, a foreign data wrapper with boxed state, an LWLock guard and a worker each survive a Postgres error, a trap and the author's own error
# needs: blood pg
# modes: dev release
cp "$PROBES/api/common/frame.h" .
blood_lib . c.a; shim shim.o shim.c -I.; link_so c.so shim.o c.a
up() { pg_up "shared_preload_libraries='$1'" "auto_explain.log_min_duration=-1" "restart_after_crash=off" "log_min_messages=log"; }
up "$PWD/c.so,auto_explain"
sql -q -v so="$PWD/c.so" -f setup.sql > setup.out; is "setup" "" "$(cat setup.out)"
sql -q -v so="$PWD/c.so" -f probe.sql | plain | grep -v '^LOCATION' > got
same "output" expected got
no_crash "no failure restarted the server"
log=$WORK/pg.log
has "a graceful worker finished its round" "worker stopping when asked" "$log"
is "each bad worker ended with status 1" 4 "$(grep -c 'background worker "probe worker [2-5]".*exited with exit code 1' "$log")"
lacks "no lock, pin or cache reference was left" "still held|leaked|leak:|not closed" "$log"
sql -q -c "select launch(4, 1, '$PWD/c.so')" > /dev/null
i=0; while [ "$(grep -c 'worker 4 started' "$log")" -lt 3 ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
is "Postgres starts a failed worker again" 3 "$(grep -c 'worker 4 started' "$log" | awk '{print ($1 > 3 ? 3 : $1)}')"

# auto_explain shares ExecutorStart. It must see good queries and must not see refused ones, on either side of us.
explained() { sql -q -c "load 'auto_explain'" -c "set auto_explain.log_min_duration=0" -c "select 'good $1'" -c "set probe.mode=$2" -c "select 'refused $1'" > /dev/null
  echo "$(grep -c "Query Text: select 'good $1'" "$log") $(grep -c "Query Text: select 'refused $1'" "$log")"; }
is "auto_explain below the hook: sees the good query only" "1 0" "$(explained below 11)"
pg_down; up "auto_explain,$PWD/c.so"
is "auto_explain loaded first: sees the good query only" "1 0" "$(explained above 13)"
is "auto_explain loaded first: the good query again after a trap" "1 0" "$(explained trap 12)"

# control: without the restored interrupt count, releasing the lock after an error goes wrong
sql -q -v so="$PWD/c.so" -f setup.sql > /dev/null
asserts=$(sql -c "show debug_assertions"); note "server assertions: $asserts"
sql -c "set probe.restore_holdoff=off" -c "select bump(1)" -c "select 'count', holdoff()" > control
if [ "$asserts" = on ]; then has "control: no restored count, so LWLockRelease asserts" 'TRAP: .*InterruptHoldoffCount > 0' "$log"
else has "control: no restored count, so interrupts stay blocked" 'count\|4294967295' control; fi
pg_down; up "$PWD/c.so"; [ "$(sql -c "select to_regproc('launch')")" ] || sql -q -v so="$PWD/c.so" -f setup.sql > /dev/null
# control: a trap in a worker's own transaction, rolled back as if it were a subtransaction
is "with AbortCurrentTransaction, no FATAL" 0 "$(grep -c 'FATAL.*RollbackAndRelease' "$log")"
sql -q -c "alter system set probe.top_abort=off" -c "select pg_reload_conf()" > /dev/null
sql -c "select launch(3, -1, '$PWD/c.so')" > /dev/null
has "control: with a subtransaction rollback the worker dies" 'FATAL: +RollbackAndReleaseCurrentSubTransaction: unexpected state STARTED' "$log"
