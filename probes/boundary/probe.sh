# proves: P1, P2, A1: errors, traps and globals cross the boundary; only the intended symbols are exported
# needs: blood pg
# modes: dev release
. "$PROBES/runtime/common/build.sh"
is "exports exactly the intended symbols" "$(echo $EXPORTS | tr ' ' '\n' | sort)" "$(exported rt.so)"
is "a normal call; its defer ran" "5|1" "$(q 'select add(2, 3), defers()')"
is "globals: a setting, before and after a change, and the current memory context" "4096 5120 ExprContext" "$(echo $(q 'select memory_setting()' "set work_mem = '5MB'" 'select memory_setting()' 'select context_name()'))"
OUT=$(q 'select add(2147483647, 1)' 'select defers()')
is "a Postgres error through Blood keeps its SQLSTATE, message and origin, and the defer ran" "ERROR:  22003: integer out of range|LOCATION:  int4pl, int.c:N|1" "$(echo "$OUT" | paste -sd '|' -)"
OUT=$(q 'select pick(1)' 'select defers()' 'select pick(99)' 'select defers(), add(20, 22)')
is "a trap is an ERROR and names its place; the defer did not run; the session goes on" \
  "2|1|ERROR:  XX000: Blood trap: bounds_check in rt:rt.pick at rt/src/boundary.blood:N: index 99 out of bounds for len 3|1|42" \
  "$(echo "$OUT" | grep -v '^LOCATION' | sed 's/blood:[0-9]*/blood:N/' | paste -sd '|' -)"
is "20,000 errors and 20,000 traps, caught" "20000|20000|$CLEAN" "$(q 'select caught(20000, false), caught(20000, true), frame_state()')"
no_crash
if [ "$OS" = darwin ]; then   # control: the linker names a symbol nobody defines
  echo 'extern int pgood_nobody(void); int pp_x(void){return pgood_nobody();}' > x.c; shim x.o x.c
  rejects "control: an undefined symbol is found" pgood_nobody ${CC:-clang} -bundle -bundle_loader "$PG_BIN/postgres" x.o -o x.so
else
  echo 'extern int pgood_nobody(void); int pp_x(void){return pgood_nobody();}' > x.c; shim x.o x.c; clang -shared x.o -o x.so
  is "control: an undefined symbol is found" pgood_nobody "$(missing x.so)"
fi
