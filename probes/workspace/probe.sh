# proves: A1, A3: an author's package with no unsafe code stands on layers, over generated bindings, in four packages
# needs: blood pg
# modes: dev release
# What a caught error, a trap and a subtransaction leave behind, with controls, is in runtime/subtransactions and runtime/traps.
MEMBERS="ext glue"
. "$PROBES/runtime/common/build.sh"
is "borrowed text in, palloced text out; a child context is deleted once" "hello, Ann|100007|65002|1" "$(q "select greet('Ann'), length(greet(repeat('x', 100000))), child('AB'), defers()")"
is "the same with a compressed value from a table" "t|600007|697000" "$(q 'create temp table t(v text)' "insert into t values (repeat('abc', 200000))" 'select pg_column_size(v) < 100000, length(greet(v)), child(v) from t')"
is "recovered inside a subtransaction: an error, a nested trap, a nested error" "777|777|777" "$(q "select guarded('select 1/0'), guarded('select trap(99)'), guarded('select run(''select 1/0'')')")"
is "nested SPI that succeeds" "5|1" "$(q "select guarded('select count(*) from generate_series(1,5)'), run('select trap(0)')")"
is "a catch without a subtransaction does not hide the error" "1|ERROR:  22012: division by zero" "$(q "select swallow('select 1')" "select swallow('select 1/0')" | head -2 | paste -sd '|' -)"
is "through two extension functions: the original message, context and origin" \
  'ERROR:  22012: division by zero|CONTEXT:  SQL statement "select 1/0"|SQL statement "select run('"'select 1/0'"')"|LOCATION:  int4div, int.c:N' \
  "$(q "select run('select run(''select 1/0'')')" | paste -sd '|' -)"
is "the same for a trap: where it happened in the author's package" \
  'ERROR:  XX000: Blood trap: bounds_check in ext:ext.trap at ext/src/ext.blood:N: index 99 out of bounds for len 3|CONTEXT:  SQL statement "select trap(99)"' \
  "$(q "select run('select trap(99)')" | grep -v '^LOCATION' | sed 's/blood:[0-9]*/blood:N/' | paste -sd '|' -)"
is "20,000 caught errors leave nothing behind" "20000|$CLEAN|0" "$(q "create function many() returns int language plpgsql as 'declare c int := 0; begin for i in 1..20000 loop begin perform run(''select 1/0''); exception when others then c := c + 1; end; end loop; return c; end'" \
  "select many(), frame_state(), (select count(*) from pg_backend_memory_contexts where name in ('child', 'pgood error'))")"
no_crash
is "the author's package asks for no unsafe service" 0 "$(grep -cE 'std\.Unsafe|std\.ffi|pgsys' ext/src/ext.blood)"
