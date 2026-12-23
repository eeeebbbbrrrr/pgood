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
  is "a page left locked is unlocked before it is unpinned (place $w)" "$(good XX000) t" "$(echo $(q "$(call $page $locked $w)" 'select page_is_free($$t$$)'))"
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

# Two pins of one page. Postgres records the lock for the page, so the shim must not take a live guard's lock for a leftover.
free() { is "  and other sessions can lock it" t "$(q "select page_is_free('t')")"; }
P() { q "select pages($1)" 'select traced()' 'select frame_state()' | grep -v '^CONTEXT\|^LOCATION' | uniq; }    # result or error, trace, state
live="lock0 unpin1(locked) unlock0:0 unpin0"
[ "$PG_MAJOR" -ge 19 ] && kept="(locked)" || kept=
is "a second pin comes and goes, and the guard keeps its lock" "$live $CLEAN" "$(echo $(P 0))"
is "the same if C code unlocks and relocks the page in between" "$live $CLEAN" "$(echo $(P 5))"
is "the same after an error" "ERROR: XX000: C code failed $live $CLEAN" "$(echo $(P 1))"
is "the same if that code had relocked the page" "ERROR: XX000: C code failed $live $CLEAN" "$(echo $(P 4))"
is "if it had only unlocked it, the guard still lowers the interrupt count" "ERROR: XX000: C code failed lock0 unpin1 lost unlock0:0 unpin0 $CLEAN" "$(echo $(P 3))"; free
is "a lock held by whoever called us survives" "unpin1(locked) kept" "$(q 'select foreign_lock()')"
is "left locked by a failed subtransaction, one pin" "unpin0 $CLEAN" "$(echo $(P 10))"; free
is "  two pins: the last one unlocks it" "unpin1$kept unpin0 $CLEAN" "$(echo $(P 11))"; free
is "  one pin, and locked again" "lock0 unlock0:0 unpin0 $CLEAN" "$(echo $(P 12))"; free
twice="ERROR: 55000: this session has the page locked already"
if [ "$PG_MAJOR" -ge 19 ]; then is "  two pins, and locked again: refused, because the lock could be live" "$twice unpin1(locked) unpin0 $CLEAN" "$(echo $(P 13))"
else is "  two pins, and locked again" "lock0 unlock0:0 unpin1 unpin0 $CLEAN" "$(echo $(P 13))"; fi; free
is "a page locked twice through two pins is refused" "$twice lock0 unlock0:0 unpin1 unpin0 $CLEAN" "$(echo $(P 14))"; free
is "a scan whose page was left locked is left to the abort" "ERROR: XX000: could not serialize access $CLEAN" "$(echo $(P 15))"; free
is "  also in a subtransaction" "$CLEAN" "$(echo $(P 16))"; free
is "a scan opened outside a subtransaction cannot move to another page inside it: Postgres refuses" 1 "$(q "select pages(17, 'big')" | grep -c 'is not owned by resource owner')"
is "control: unlocking whatever is locked takes the guard's lock" "lock0 unpin1 lost unlock0:0 unpin0" "$(echo $(q "select break_rule('unlock-any')" 'select pages(0)'))"
is "control: and the caller's" "unpin1 lost" "$(echo $(q "select break_rule('unlock-any')" 'select foreign_lock()' | tail -1))"

lacks "no resource leaked in any statement that succeeded" 'WARNING:.*(leak|not closed|not released|still active)' "$WORK/pg.log"
no_crash

# Last, because a server with assertions dies. From 19 a content lock belongs to the pin, not to the LWLock list that every abort releases.
# lost RULE TABLE SQL: without the rule; sets R to what became of the page
lost() { local n=$(crashes); q "select break_rule('$1')" "$3" > /dev/null; settle
  if [ "$(crashes)" -gt "$n" ]; then R=crash; else R=$(q "select page_is_free('$2')"); fi; }
if [ "$ASSERTS" = on ]; then WANT=crash WHY="fails an assertion"; elif [ "$PG_MAJOR" -ge 19 ]; then WANT=f WHY="locks it for every session, for good"; else WANT=t WHY="is repaired by the abort before 19"; fi
lost unpin-locked t "select hold_and_fail($page, $locked, 0, 't')"; is "control: unpinning a locked page $WHY" $WANT "$R"
lost end-scan v "select pages(15, 'v')"; is "control: ending a scan with its page locked $WHY" $WANT "$R"
[ "$PG_MAJOR" -lt 19 ] && WANT=t WHY="is unlocked by the subtransaction's abort before 19"
lost unpin-locked u "select hold_and_fail($page, $locked, 2, 'u')"; is "control: a page pinned outside a failed subtransaction $WHY" $WANT "$R"
n=$(crashes); sql -c "set statement_timeout = 200" -c "select break_rule('lock-twice')" -c "select pages(14, 'w')" > /dev/null 2>&1 &
sleep 2
if [ "$(crashes)" -gt "$n" ]; then ok "control: locking a page twice fails an assertion"
else is "control: locking a page twice waits forever, and no timeout ends it" 1 "$(q "select count(*) from pg_stat_activity where query like '%pages(14%' and state = 'active' and pid <> pg_backend_pid()")"; fi
