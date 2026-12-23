# proves: RUNTIME-P21, 2.4: after a caught error a release has nothing to do, because the abort releases everything, wherever Blood was called from
# needs: blood pg
EXTRA_C=test.c; SETTINGS="dynamic_library_path='$PWD:\$libdir'"; . "$PROBES/runtime/common/build.sh"
things=(- pin relation "syscache tuple" "table scan" "active snapshot" "registered snapshot" "row type" file SPI LWLock "locked page")
free() { q "select all_free('${1:-t}')"; }      # asked from another session
quiet() { lacks "$1" 'WARNING' "$WORK/pg.log"; }

for w in $(seq 11); do
  is "${things[$w]}: an ordinary release works" "00000 good t" "$(echo $(q "select hold_and_fail($w, 0, 0)") $(free))"
  is "  not released when the statement fails" "1 $CLEAN t" "$(echo $(q "select hold_and_fail($w, 4, 0)" 'select frame_state()' | grep -c 'failed as another' ) $(q 'select frame_state()') $(free))"
  is "  nor when a subtransaction fails, and the statement goes on" "XX000 good t" "$(echo $(q "select hold_and_fail($w, 4, 1)") $(free))"
done
# Held outside a subtransaction that fails, and released after it. 10 and 11 are missing: the abort of any subtransaction
# releases LWLocks, and before 19 page locks, that were taken outside it. In C too.
for w in $(seq 9); do is "${things[$w]}: held across a failed subtransaction, released afterwards" "XX000 good t" "$(echo $(q "select hold_and_fail($w, 4, 2)") $(free))"; done
is "another page left locked by the code that failed" "XX000 good t" "$(echo $(q 'select hold_and_fail(1, 2, 1)') $(free))"
is "our own page left locked by it" "XX000 good t" "$(echo $(q 'select hold_and_fail(1, 3, 1)') $(free))"
is "the same when the statement fails" "1 t" "$(echo $(q 'select hold_and_fail(1, 3, 0)' | grep -c 'our page locked') $(free))"

# nextval sets another resource owner, then waits for the sequence's lock. No PG_TRY.
sql -c "begin; alter sequence s increment 1; select pg_sleep(60)" > /dev/null 2>&1 & BLOCKER=$!
for i in $(seq 100); do [ "$(sql -c "select count(*) from pg_locks where relation = 's'::regclass and granted and mode = 'ShareRowExclusiveLock'")" = 1 ] && break; sleep 0.1; done
is "nextval fails on a lock timeout and leaves another owner" "55P03 good 55P03 good t" "$(echo $(q "set lock_timeout = 100" 'select hold_and_fail(1, 1, 1)' 'select hold_and_fail(1, 1, 2)') $(free))"
sql -c "select pg_terminate_backend(pid) from pg_locks where relation = 's'::regclass and granted" > /dev/null; wait $BLOCKER
quiet "no WARNING about a leaked resource"

is "a background worker that fails outside a transaction exits, and its lock is free" "t t 1" "$(echo $(q 'select run_worker()') $(free) $(grep -c 'background worker "probe".* exited with exit code 1' "$WORK/pg.log"))"
has "  it failed with the error that its body met" "cleanup failed too" "$WORK/pg.log"
no_crash

# What Postgres itself does not repair at a subtransaction abort is the same after a PL/pgSQL exception block. PGOOD leaves it alone.
is "a replication slot stays acquired after an exception block in PL/pgSQL" t \
  "$(q "do \$\$ begin perform pg_replication_slot_advance('unused', pg_current_wal_lsn()); exception when others then null; end \$\$" "select active from pg_replication_slots")"

# Controls: releases that call through after an error. Last, because a server with assertions dies.
# From 19 a page lock belongs to the pin, and is lost with it.
through() { local n; n=$(crashes); q "select break_rule('skip-releases')" "$2" > /dev/null; settle; if [ "$(crashes)" -gt "$n" ]; then R=crash; else R=$(free $1); fi; }
if [ "$ASSERTS" = on ]; then WANT=crash WHY="fails an assertion"; elif [ "$PG_MAJOR" -ge 19 ]; then WANT=f WHY="locks it for every session, for good"; else WANT=t WHY="does no harm before 19"; fi
through u "select hold_and_fail(1, 3, 0, 'u')"; is "control: unpinning a page that failed code left locked $WHY" $WANT "$R"
if [ "$ASSERTS" = on ]; then through v "select hold_and_fail(11, 4, 1, 'v')"; is "control: unlocking after errfinish zeroed the interrupt count fails an assertion" crash "$R"; fi
