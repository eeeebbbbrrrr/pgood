# proves: F1, F2, F3, F4, F5, F6, F10, V1, V2, V4: each fix for a review finding works, and the old behavior fails
# needs: pg
shim fix.o fix.c; link_so fix.so fix.o; pg_up
must sql -v ON_ERROR_STOP=1 -v so="$PWD/fix.so" -f fix.sql
q() { local s a=(); for s in "$@"; do a+=(-c "$s"); done; sql -q -v VERBOSITY=verbose "${a[@]}" | plain; }

is "F1: the original error survives a finally body that fails" "ERROR:  22012: original" "$(q 'select finally_hook(true)' | head -1)"
is "control: V1, with the error still in flight it is lost" 0 "$(q 'select finally_hook(false)' | grep -c '22012: original')"

OUT=$(q 'select log_messages(true)')
is "F2: a log hook with a fixed buffer sees both messages, and so does the client" "first second 2" \
  "$(echo $(echo "$OUT" | sed -nE 's/^WARNING:  01000: //p; /^[-0-9]+$/p'))"

is "F3: a loop of recovered errors ends when canceled" "ERROR:  57014: canceling statement due to statement timeout" "$(q "set statement_timeout = '200ms'" 'select swallow(true)' | head -1)"
is "control: with recovery from everything, the cancel is swallowed" "cancel was swallowed" "$(q "set statement_timeout = '200ms'" 'select swallow(false)')"

OUT=$(q 'call commit_then_trap(true)' "select 'healthy'")
is "F4: commit, subtransaction, trap: one error, then a working session" "ERROR:  XX000: trap stand-in healthy" "$(nl=$(echo "$OUT" | head -1); echo "$nl $(echo "$OUT" | tail -1)")"
OUT=$(q 'call commit_then_trap(false)' "select 'healthy'" rollback)
is "control: V4, the next statement is refused and ROLLBACK is fatal" "0 1" "$(echo $(echo "$OUT" | grep -c '^healthy') $(echo "$OUT" | grep -c '^FATAL'))"

is "F5: a generation is live before a reset, dead after it, and dead when the address is reused" "live=1 after_reset=0 same_address=1 after_reuse=0 left=0" "$(q 'select kept()')"

OUT=$(q "select holding('pg_class'::regclass, false)" "select holding('pg_class'::regclass, true)" 'select holdoff()')
is "F6: a page lock and an LWLock both raise InterruptHoldoffCount" "before=0 page=1 lwlock=1 after=0" "$(echo "$OUT" | head -1)"
is "F6: it is back to 0 after a failure under a lock" 0 "$(echo "$OUT" | tail -1)"

is "F10: after three nested failures a counter with PG_FINALLY is right; control: a plain one is 3 too high" "plain=4 finally=1" "$(q 'select depth_on()' 'select boom(2)' 'select depths()' | tail -1)"
no_crash

# Last, because it can kill the backend.
OUT=$(q 'select log_messages(false)' "select 'healthy'"); N=$(crashes)
if [ "$N" -gt 0 ] || [ "$(echo "$OUT" | grep -cE '^WARNING:  01000: (first|second)$')" -lt 2 ]; then ok "control: V2, a log hook that catches an error loses messages or crashes"
elif [ "$(sql -c 'show debug_assertions')" = off ]; then note "V2 not visible: this server does not overwrite freed memory"
else bad "control: V2, a log hook that catches an error loses messages or crashes" "$OUT"; fi
note "V2 here: crashes=$N, client saw: $(echo $OUT | cut -c 1-160)"
