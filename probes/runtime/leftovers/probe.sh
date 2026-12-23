# proves: RUNTIME-P21, 2.4, 5.2: what failed C code leaves behind does not break a defer that runs before the abort, or anything after it
# needs: blood pg
. "$PROBES/runtime/common/build.sh"
good() { echo "$1 released owner=1 snapshot=1 user=1 spi=1"; }     # the SQLSTATE that was caught, then what is right afterwards
page=1 spi=2 snapshot=3                                                         # what Blood holds
nextval=1 locked=2 open_spi=3 open_snapshot=4 other_user=5 slot=6               # what fails
call() { echo "select hold_and_fail($1, $2, $3)"; }

# nextval sets the owner to the top transaction's, then waits for the sequence's lock. No PG_TRY.
hold_sequence() { sql -c "begin; alter sequence s increment 1; select pg_sleep(60)" > /dev/null 2>&1 & BLOCKER=$!
  for i in $(seq 100); do [ "$(sql -c "select count(*) from pg_locks where relation = 's'::regclass and granted and mode = 'ShareRowExclusiveLock'")" = 1 ] && return; sleep 0.1; done; bad "the sequence is locked"; }
free_sequence() { sql -c "select pg_terminate_backend(pid) from pg_locks where relation = 's'::regclass and granted" > /dev/null; wait $BLOCKER; }
T="set lock_timeout = 100"
hold_sequence
OUT=$(q "$T" "$(call $page $nextval 0)" 'select gave()' 'select frame_state()')
is "nextval fails on a lock timeout, and the pin is released" "1 released $CLEAN" "$(nth 1 | grep -c 55P03) $(echo $(echo "$OUT" | tail -2))"
is "the same inside a subtransaction, which has its own owner" "$(good 55P03)" "$(q "$T" "$(call $page $nextval 1)")"
is "the same with only nextval inside the subtransaction" "$(good 55P03)" "$(q "$T" "$(call $page $nextval 2)")"
is "control: without restoring the owner, the pin cannot be released" 1 "$(q "$T" "select break_rule('restore-owner')" "$(call $page $nextval 0)" 'select gave()' | grep -c '^buffer.*is not owned by resource owner TopTransaction')"
is "control: the frame's owner is the wrong one inside a subtransaction" 1 "$(q "$T" "select break_rule('owner-of-shim')" "$(call $page $nextval 1)" | grep -c 'is not owned by resource owner')"
is "after a timeout the same transaction can wait for the lock again" "$(good 55P03) $(good 55P03)" "$(echo $(q "$T" begin "$(call $page $nextval 1)" "$(call $page $nextval 1)" commit))"
free_sequence

# The page is still locked by code that no longer runs.
for w in 1 2; do
  is "a page left locked is unlocked and unpinned (place $w)" "$(good XX000) t" "$(echo $(q "$(call $page $locked $w)" 'select page_is_free($$t$$)'))"
  is "  and other sessions can lock it" t "$(q 'select page_is_free($$t$$)')"
done
OUT=$(q "$(call $page $locked 0)" 'select gave()' 'select frame_state()'); is "the same when the statement fails" "released $CLEAN" "$(echo $(echo "$OUT" | tail -2))"

# Stacks: our release takes the entry that failed code left on top, and the abort takes ours.
is "SPI left connected"           "$(good XX000)" "$(q "$(call $spi $open_spi 1)")"
is "  outside the subtransaction" "$(good XX000)" "$(q "$(call $spi $open_spi 2)")"
is "a snapshot left active"       "$(good XX000)" "$(q "$(call $snapshot $open_snapshot 1)")"
is "  outside the subtransaction" "$(good XX000)" "$(q "$(call $snapshot $open_snapshot 2)")"

is "the user is restored by the abort, but a getter called before it sees the other one" "$(good XX000) f" "$(echo $(q "$(call $page $other_user 1)" 'select user_seen_early()'))"

# Only PostgresMain releases a replication slot after an error.
active="select active from pg_replication_slots"
is "a slot that failed code acquired is released with the subtransaction" "$(good 55000) f" "$(echo $(q "$(call $page $slot 1)" "$active"))"
is "control: without that it stays acquired" "$(good 55000) t" "$(echo $(q "select break_rule('release-slot')" "$(call $page $slot 1)" "$active" | tail -2))"
is "control: as it does after a PL/pgSQL exception block" t "$(q "do \$\$ begin perform pg_replication_slot_advance('unused', pg_current_wal_lsn()); exception when others then null; end \$\$" "$active")"

lacks "no resource leaked in any statement that succeeded" 'WARNING:.*(leak|not closed|not released|still active)' "$WORK/pg.log"
no_crash

# Last, because a server with assertions dies. From 19 a content lock belongs to the pin, not to the LWLock list that every abort releases.
# unpin WHERE TABLE: without the rule; sets R to what became of the page
unpin() { local n=$(crashes); q "select break_rule('unlock-first')" "select hold_and_fail($page, $locked, $1, '$2')" > /dev/null; settle
  if [ "$(crashes)" -gt "$n" ]; then R=crash; else R=$(q "select page_is_free('$2')"); fi; }
unpin 0 t
if [ "$ASSERTS" = on ]; then is "control: unpinning a locked page fails an assertion" crash "$R"
elif [ "$PG_MAJOR" -ge 19 ]; then is "control: unpinning a locked page locks it for every session, for good" f "$R"
else is "control: before 19 the abort still releases that lock" t "$R"; fi
unpin 2 u
if [ "$PG_MAJOR" -lt 19 ]; then is "control: before 19 a subtransaction abort releases it before the unpin" t "$R"
elif [ "$ASSERTS" = on ]; then is "control: from 19 not even a subtransaction abort unlocks a page pinned outside it" crash "$R"
else is "control: from 19 not even a subtransaction abort unlocks a page pinned outside it" f "$R"; fi
