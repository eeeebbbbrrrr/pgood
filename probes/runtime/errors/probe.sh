# proves: RUNTIME-P2, P5, P6: errors cross a call intact, a failure while saving one is contained, saved errors do not pile up
# needs: blood pg
# modes: dev release
. "$PROBES/runtime/common/build.sh"
LOST="error detail was lost while the error was being saved"

OUT=$(q "select run('select 41 + 1')" "select run('select 1/0')" 'select defers()' 'select frame_state()')
is "a call that works" 42 "$(nth 1)"
is "an error keeps its SQLSTATE and text" "ERROR:  22012: division by zero" "$(nth 2)"
is "and its context and location" 'CONTEXT: SQL statement "select 1/0" LOCATION: int4div, int.c:N' "$(echo $(nth 3,4))"
is "defer ran, both times" 2 "$(nth 5)"
is "nothing left behind" "$CLEAN" "$(nth 6)"

OUT=$(q "select swallow('select 1/0')" 'select count(*) from t' 'select frame_state()')
is "an error dropped without a subtransaction is raised anyway" "ERROR:  22012: division by zero" "$(nth 1)"
is "and a later subtransaction does not hide it" "0 $CLEAN" "$(echo $(nth 4,5))"

# Blood calls SQL, which calls Blood, which fails.
OUT=$(q "select run('select run(''select run(''''select 1/0'''')'')')" 'select defers()' 'select frame_state()')
is "an error through three calls" "ERROR:  22012: division by zero" "$(nth 1)"
is "each of the three ran its defer" 3 "$(echo "$OUT" | tail -2 | head -1)"
is "nothing left behind by three calls" "$CLEAN" "$(echo "$OUT" | tail -1)"

# P2: running out of memory while copying the error
OUT=$(q "select break_rule('fail-while-saving')" "select run('select 1/0')" 'select defers()' 'select frame_state()' "select break_rule('')" "select run('select 7')")
is "P2: SQLSTATE survives a failure while saving" "ERROR:  22012: $LOST" "$(nth 2)"
is "P2: defer ran, and the backend works" "1 $CLEAN 7" "$(echo $(echo "$OUT" | tail -4))"

# P5: many recovered errors in one call, then in many
is "P5: 20,000 errors recovered in one call, no ErrorData left" 20000 "$(q "select many('select 1/0', 20000)")"
is "P5: 20,000 calls leave nothing" "20000 $CLEAN" "$(echo $(q "select sum(many('select 1/0', i - i + 1)) from generate_series(1, 20000) i" 'select frame_state()'))"

# An error that Blood holds while others arrive
is "an error held while a thousand others are recovered comes back whole" \
  'ERROR: 23505: duplicate key value violates unique constraint "one" DETAIL: Key (i)=(1) already exists. CONTEXT: SQL statement "insert into u values (1)" SCHEMA NAME: public TABLE NAME: u CONSTRAINT NAME: one' \
  "$(echo $(q 'select first(1000)' | grep -v LOCATION))"
is "nine failures in cleanup do not hide the error" 'ERROR:  22P02: invalid input syntax for type integer: "x"' "$(q 'select cleanups(9)' | head -1)"
OUT=$(q "select translate('select 1/0')" 'select frame_state()')
is "an error of Blood's own replaces the one it was made from" "ERROR:  22P02: bad row: division by zero" "$(nth 1)"
is "nothing left behind" "$CLEAN" "$(echo "$OUT" | tail -1)"

# P6: text from Blood is never a format
M='bad point: %s 100%% %m %n'
OUT=$(q "select raise_it('$M')" 'select frame_state()')
is "P6: message, detail and hint are literal" "ERROR: 22P02: $M DETAIL: detail of $M HINT: hint of $M" "$(echo $(nth 1,3))"
is "P6: nothing left behind" "$CLEAN" "$(echo "$OUT" | tail -1)"
is "an error of Blood's own gets the server's CONTEXT, once" 1 "$(q "select in_plpgsql('x')" | grep -c 'PL/pgSQL function in_plpgsql')"
is "so does one that Postgres raised" 1 "$(q "do \$\$ begin perform run('select 1/0'); end \$\$" | grep -c 'PL/pgSQL function inline_code_block')"
no_crash

# Last, because it jumps over Blood. The library is built again without the nested guard.
sed 's/^	PG_TRY();.*/	do {/; s/^	PG_CATCH();/	} while (0); if (0)/; s/^	PG_END_TRY();$//' pgsys/pgood.c > bare.c
q "select break_rule('fail-while-saving')" "select run('select 1/0')" > /dev/null
cc bare.o bare.c -DCopyErrorData=probe_copy; link_so bare.so bare.o wrappers.o entries.o test.o rt.a ${STRIP:-}
for f in 'break_rule(text) returns void' 'run(text) returns int' 'defers() returns int'; do echo "create or replace function $f language c as '$PWD/bare.so';"; done > bare.sql; must sql -f bare.sql
OUT=$(q "select break_rule('fail-while-saving')" "select run('select 1/0')" 'select defers()')
is "control: without the nested guard the SQLSTATE is replaced" "ERROR:  XX000: simulated failure while copying" "$(nth 2)"
is "control: and defer is skipped" 0 "$(echo "$OUT" | tail -1)"
