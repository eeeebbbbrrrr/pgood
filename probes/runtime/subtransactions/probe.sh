# proves: RUNTIME-P3, P4, P16, RUNTIME-W6: subtransactions work through bindings alone; leaving one open does not compile; a trap inside one leaves it open, exactly as an error in C does
# needs: blood pg
# modes: dev release
EXTRA_C=test.c; . "$PROBES/runtime/common/build.sh"
rows="select 'rows ' || coalesce(string_agg(i::text, ',' order by i), 'none') from t"

is "P3: the inner failure undoes only its own row; owner and context are the caller's" \
  "22012 inside=true outside=true rows 1,3 $CLEAN" "$(echo $(q "select nested('select 1/0')" "$rows" 'select frame_state()'))"
q 'truncate t' > /dev/null
OUT=$(q 'select dropped_inside()' "$rows" 'select frame_state()')
is "an error dropped inside a subtransaction that is then released still fails the statement" "1 rows none $CLEAN" "$(echo $(echo "$OUT" | grep -c 'ERROR:  22012') $(echo "$OUT" | tail -2))"
no() { cp "reject/$1.blood" rt/src; rejects "$2" "$3" blood check rt; rm "rt/src/$1.blood"; }
no open     "leaving a subtransaction open does not compile" linear_not_consumed
no on_error "nor does ending it only when nothing fails"     linear_not_consumed
no twice    "nor ending it twice"                            use_after_move

is "the runtime names no subtransaction" "" "$(cat pgsys/pgood.? pgsys/src/error.blood rt/src/rt.blood | grep -i 'sub_*trans\|subxact')"

OUT=$(q 'call commit_then_trap(9)' 'select frame_state()')
is "P16: a trap after COMMIT is an ordinary error, and the session works" "1 $CLEAN" "$(nth 1 | grep -c 'XX000: Blood trap: .*bounds_check') $(echo "$OUT" | tail -1)"
no_crash

# A trap inside a subtransaction. Blood's frames are gone, so nothing ends it. `after` runs statements after one that
# fails so, and gives what each said, by its SQLSTATE; c_open does the same in C.
after() { q "$@" | grep -E '^(ERROR|FATAL|rows|top=|[0-9]+$)' | sed -E 's/^(ERROR|FATAL): *([0-9A-Z]{5}).*/\1 \2/' | paste -sd ';' - | sed "s|$CLEAN|clean|"; settle; }
# both NAME WANT SQL..  (F stands for the function)
both() { local name=$1 want=$2 t c; shift 2
  t=$(after "${@//F/trap_open(9)}"); q 'truncate t' > /dev/null; c=$(after "${@//F/c_open(9)}"); q 'truncate t' > /dev/null
  is "$name" "$want" "$t"; is "  the same as in C" "$c" "$t"; }
both "P4: outside a block, the next statement is refused, and ROLLBACK ends the session" "ERROR XX000;ERROR 25P02;FATAL XX000" 'select F' 'select 1' rollback
both "in a block, ROLLBACK cleans up" "ERROR XX000;ERROR 25P02;1;clean" begin 'select F' 'select 1' rollback 'select 1' 'select frame_state()'
both "ROLLBACK TO a savepoint too, and the block goes on" "ERROR XX000;clean;rows 7" begin 'insert into t values (7)' 'savepoint a' 'select F' 'rollback to a' commit 'select frame_state()' "$rows"
n=$(crashes); T=$(after "select caught('trap_open', 1)" 'select 1' 'select frame_state()'); m=$(crashes); C=$(after "select caught('c_open', 1)" 'select 1' 'select frame_state()')
note "under an EXCEPTION block of PL/pgSQL: $([ "$m" -gt "$n" ] && echo 'an assertion fails' || echo "$T")"
is "under an EXCEPTION block of PL/pgSQL it damages the same as in C" "$C $((m - n))" "$T $(($(crashes) - m))"
is "  an assertion fails, in a server that has them" "$ASSERTS" "$([ "$m" -gt "$n" ] && echo on || echo off)"
# Without assertions the session goes on inside the subtransaction, and does not say so.
if [ "$ASSERTS" != on ]; then for f in trap_open c_open; do lost() { q 'truncate t' > /dev/null; echo "$(after "$@");$(q "$rows")"; }
  q "truncate t" > /dev/null
  is "  otherwise what the session writes from then on is lost ($f)" "rows none" "$(q "select caught('$f', 1)" 'insert into t values (8)' > /dev/null; q "$rows")"
  is "  and ROLLBACK ends it" "FATAL XX000;rows none" "$(lost "select caught('$f', 1)" rollback)"
  is "  in a block, COMMIT keeps the rest and all is well" "clean;rows 8" "$(lost begin "select caught('$f', 1)" 'insert into t values (8)' commit 'select frame_state()')"; done; fi
