# proves: RUNTIME-P9 (allocation), H1: a trap is one failed statement, wherever it happens, and nothing remembers it afterwards
# needs: blood pg
# modes: dev release
. "$PROBES/runtime/common/build.sh"
one() { echo $(q "$@" | sed -E 's/(Blood trap: trap: [a-z_]+).*/\1/' | grep -v LOCATION); }

is "a trap is XX000 and skips defer; the next call is clean" "3 1 ERROR: XX000: Blood trap: trap: bounds_check 1 5 $CLEAN" \
  "$(one 'select trap(2)' 'select defers()' 'select trap(9)' 'select defers()' 'select leaf(5)' 'select frame_state()')"
is "a trap in an inner call, recovered by the outer one, does not stick to it" "XX000 $CLEAN" "$(one "select recover('select trap(9)')" 'select frame_state()')"
is "nor to a later one that cannot trap" "XX000 5" "$(one "select recover('select trap(9)')" 'select leaf(5)')"
is "a trap in a defer replaces the error in flight" "ERROR: XX000: Blood trap: trap: bounds_check $CLEAN" "$(one 'select trap_in_defer(9)' 'select frame_state()')"
is "a trap with interrupts held leaves none held" "ERROR: XX000: Blood trap: trap: bounds_check $CLEAN" "$(one 'select trap_held(9)' 'select frame_state()')"
is "P9: an impossible allocation is 53200, and the next one works" "1 ERROR: 53200: Blood trap: trap: arena_out_of_memory 1 $CLEAN" \
  "$(one 'select alloc(4)' 'select alloc(1000000000000000)' 'select alloc(4)' 'select frame_state()')"

q 'select trap_named(9)' > named; lacks "no hash reaches the user" "[0-9a-f]{64}" named; has "the file and line do" "at rt/src/traps.blood:[0-9]+: index 9" named
note "$(head -1 named)"
OUT=$(q "select break_rule('trap-again')" 'select trap(9)' 'select frame_state()' 'select leaf(5)' "select recover('select trap(9)')" 'select leaf(5)')
is "a trap in the code that reports a trap is still one failed statement" "ERROR: XX000: Blood trapped, and again while that was reported $CLEAN 5 XX000 5" "$(echo $(echo "$OUT" | grep -v LOCATION))"
q "select break_rule('strip-hashes')" 'select trap_named(9)' > raw; has "control: the raw message has one" "#[0-9a-f]{64}" raw

# What traps cost in memory. Each leaks what its frames owned; errors must not.
cat > leak.sql <<'Q'
create procedure again(q text, n int) language plpgsql as $$
begin for i in 1..n loop begin execute q; exception when others then null; end; end loop; end $$;
select pg_backend_pid() as pid \gset
\setenv PID :pid
call again('select recover(''select 1/0'')', 5000);
call again('select trap(9)', 1000);
\! ps -o rss= -p $PID
call again('select recover(''select 1/0'')', 50000);
\! ps -o rss= -p $PID
call again('select trap(9)', 50000);
\! ps -o rss= -p $PID
Q
sql -q -f leak.sql > leak.out; set -- $(cat leak.out)
[ $# = 3 ] || { bad "three memory readings" "$(cat leak.out)"; exit; }
note "backend memory, kB: after 50000 recovered errors $(($2 - $1)), after 50000 traps with a 3-element Vec $(($3 - $2))"
[ $(($2 - $1)) -lt 4096 ] && ok "recovered errors do not grow the backend" || bad "recovered errors do not grow the backend" "$(($2 - $1)) kB"
no_crash
