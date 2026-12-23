# proves: RUNTIME-P20, F1, F10: a Blood log hook sees every message and harms none, also when it traps; a counter lowered by `defer` survives errors
# needs: blood pg
# modes: dev release
[ "$PG_MAJOR" -ge 18 ] || sed -i.bak -e 's/count: u64)/count: u64, once: bool)/' -e 's/direction, count)?/direction, count, once)?/' src/hooks.blood
SETTINGS="log_line_prefix='%a: '"
. "$PROBES/runtime/common/build.sh"
warnings() { echo $(echo "$1" | sed -nE 's/^WARNING:  01000: //p'); }

OUT=$(q 'select log_hook(0)' 'select seen() is null' 'select two()' 'select seen()')
is "the hook and the client see both messages" "first second|2 [19 64] second" "$(warnings "$OUT")|$(echo "$OUT" | tail -1)"

# Every line that the server writes for one session, with the hook in place and at the lowest useful level.
many() { local n=many$1; sql -q -c "set application_name = '$n'" -c 'select log_hook('$1')' -c 'set log_min_messages = debug1' -c 'select length(seen()) > 0' \
    -c 'create temp table many(i int primary key)' -c "do 'begin for i in 1..2000 loop raise log ''line %'', i; begin perform 1/0; exception when others then null; end; end loop; end'" \
    -c "select 'seen ' || split_part(seen(), ' ', 1)" > out.$n; SEEN=$(sed -n 's/^seen //p' out.$n); sed -n "/^$n: LOG:  line 1\$/,\$p" "$WORK/pg.log" > log.$n
  WRITTEN=$(grep -cE "^$n: LOG:  line [0-9]+\$" log.$n); }
many 0
is "at debug1, all 2,000 lines are whole in the server's log" 2000 "$WRITTEN"
[ "${SEEN:-0}" -ge 2000 ] && ok "and the hook saw each of them" || bad "and the hook saw each of them" "$SEEN"
many 1
is "the same when the hook traps every time" 2000 "$WRITTEN"
is "a trap in the hook changes nothing for the client" "first second|2|$CLEAN" "$(OUT=$(q 'select log_hook(1)' 'select two()' 'select frame_state()'); echo "$(warnings "$OUT")|$(echo "$OUT" | grep '^2$')|$(echo "$OUT" | tail -1)")"
is "nor for a Blood call that is live around it" "first second|2" "$(OUT=$(q 'select log_hook(1)' "select run('select two()')"); echo "$(warnings "$OUT")|$(echo "$OUT" | tail -1)")"
has "a message with its context keeps both" "CONTEXT:  PL/pgSQL function inline_code_block" log.many1
for m in 0 1; do OUT=$(q "select log_hook($m)" 'select trap_now(9)' 'select trap_late()' 'select two()' 'select frame_state()')
  is "a trap in a function and one in a callback are reported whole$([ $m = 1 ] && echo ', although the log hook traps at each report')" "1 1 first second|$CLEAN" \
    "$(for l in ERROR WARNING; do echo "$OUT" | grep -cE "^$l: +XX000: Blood trap: bounds_check .*hooks.blood"; done | tr '\n' ' ')$(warnings "$OUT")|$(echo "$OUT" | tail -1)"; done

OUT=$(q "select finish('select 1/0')" "select finish('select 1')")
is "the first error reaches the client, although one more came while it was on its way" "ERROR:  22012: division by zero" "$(nth 1)"
has_late() { echo "$OUT" | grep -c "XX000: cleanup failed too"; }
is "control: that later error is raised when it is the only one" 1 "$(has_late)"

is "after three nested failures a counter lowered by defer is right; control: a plain one is 3 too high" "plain=4 deferred=1" "$(q 'select depth_on()' 'select boom(2)' 'select depths()' | tail -1)"
no_crash

# Last, because it can kill the backend: a hook that catches an error loses the message that is being reported.
OUT=$(q 'select log_hook(2)' 'select two()' "select 'healthy'"); N=$(crashes)
if [ "$N" -gt 0 ] || [ "$(warnings "$OUT")" != "first second" ]; then ok "control: a log hook that calls Postgres and catches an error loses messages or crashes"
elif [ "$ASSERTS" = off ]; then note "control not visible: this server does not overwrite freed memory"
else bad "control: a log hook that calls Postgres and catches an error loses messages or crashes" "$OUT"; fi
note "that control here: crashes=$N, client saw: $(echo $OUT | cut -c 1-160)"
