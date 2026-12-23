# proves: API-P2: a chained hook, a foreign data wrapper with boxed state, an LWLock guard and a worker each survive a Postgres error, a trap and the author's own error
# needs: blood pg
# modes: dev release
SYMBOLS=SignalHandlerForShutdownRequest
# One call differs between majors. The tool gates such lines with @pg.only (00, section 6.3).
[ "$PG_MAJOR" -ge 17 ] || sed -i.bak '/create_foreignscan_path/s/, p(0))?$/)?/' src/glue.blood
[ "$PG_MAJOR" -lt 18 ] || sed -i.bak 's/p(0), 10\.0, 1\.0/p(0), 10.0, 0, 1.0/' src/glue.blood
preload() { echo "shared_preload_libraries='$1'
dynamic_library_path='$PWD:\$libdir'
auto_explain.log_min_duration=-1
restart_after_crash=off
log_min_messages=error"; }
SETTINGS=$(preload "$PWD/rt.so,auto_explain")
. "$PROBES/runtime/common/build.sh"
sql -q -f probe.sql | plain | grep -v '^LOCATION' | sed -E 's/(blood):[0-9]+/\1:N/' > got
same "output" expected got
no_crash "no failure restarted the server"
log=$WORK/pg.log
has "a graceful worker finished its round" "worker stopping when asked" "$log"
is "each bad worker ended with status 1" 4 "$(grep -c 'background worker "probe worker [2-5]".*exited with exit code 1' "$log")"
lacks "no lock, pin or cache reference was left" "still held|leaked|leak:|not closed" "$log"
sql -q -c "select launch(4, 1)" > /dev/null
i=0; while [ "$(grep -c 'worker 4 started' "$log")" -lt 3 ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
is "Postgres starts a failed worker again" 3 "$(grep -c 'worker 4 started' "$log" | awk '{print ($1 > 3 ? 3 : $1)}')"

# auto_explain shares ExecutorStart. It must see good queries and must not see refused ones, on either side of us.
explained() { sql -q -c "load 'auto_explain'" -c "set auto_explain.log_min_duration=0" -c "select 'good $1'" -c "set probe.mode=$2" -c "select 'refused $1'" > /dev/null
  echo "$(grep -c "Query Text: select 'good $1'" "$log") $(grep -c "Query Text: select 'refused $1'" "$log")"; }
is "auto_explain below the hook: sees the good query only" "1 0" "$(explained below 11)"
pg_down; pg_up "$(preload "auto_explain,$PWD/rt.so")"
is "auto_explain loaded first: sees the good query only" "1 0" "$(explained above 13)"
is "auto_explain loaded first: the good query again after a trap" "1 0" "$(explained trap 12)"
