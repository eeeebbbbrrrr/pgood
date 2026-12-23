# proves: RULES-P7: four misuses of the C API give wrong rows or lose data without an error; the correct use does not
# needs: pg
shim misuse.o misuse.c -Werror=implicit-function-declaration; link_so misuse.so misuse.o
pg_up "autovacuum=off" "shared_buffers=16MB"
note "assertions: $(sql -c 'show debug_assertions')"
f() { echo "create function $1 language c strict as '$PWD/misuse.so';"; }
{ f "slot_after_false(regclass, regclass, bool) returns text"; f "bitmap_then_fetch(regclass, regclass, int, bool) returns text"
  f "insert_into_two(regclass, regclass, regclass, int[], int[], bool) returns void"; f "read_block(regclass, bool) returns bool"; } > f.sql
must sql -q -v ON_ERROR_STOP=1 -f f.sql

# 1. The slot after index_getnext_slot returned false. Row 2 is deleted but still in the index; each row fills a page.
must sql -q -v ON_ERROR_STOP=1 -c "create table s(id int, v text); alter table s alter v set storage plain" -c "insert into s values (1, rpad('one', 5000)), (2, rpad('two', 5000))" -c "create index si on s(id)" -c "delete from s where id = 2"
is "a slot read after false gives a row that never existed" "1 row, then (1,two)" "$(sql -c "select slot_after_false('s', 'si', false)")"
is "control: cleared after false, it gives nothing" "1 row, then nothing" "$(sql -c "select slot_after_false('s', 'si', true)")"

# 2. A bitmap scan whose snapshot is not an MVCC snapshot. The other session holds lock 1 until it has replaced the row.
cat > other.sql <<'S'
select pg_advisory_lock(1);
do $$ begin while not exists (select from pg_locks where locktype = 'advisory' and not granted) loop perform pg_sleep(0.05); end loop; end $$;
vacuum (index_cleanup on, truncate off) b;
insert into b values (99);
select pg_advisory_unlock(1);
S
replaced() {  # replaced MVCC   what a search for k=10 fetches after its row was replaced by k=99
  must sql -q -v ON_ERROR_STOP=1 -c "set client_min_messages = error" -c "drop table if exists b" -c "create table b(k int)" -c "create index bi on b(k)" -c "insert into b values (10)" -c "delete from b"
  sql -q -v ON_ERROR_STOP=1 -f other.sql > other.out & 
  until [ "$(sql -c "select count(*) from pg_locks where locktype = 'advisory' and granted")" = 1 ]; do sleep 0.1; done
  sql -c "select bitmap_then_fetch('b', 'bi', 10, $1)"; wait $!; }
is "SnapshotSelf: a search for k=10 fetches k=99" "1 in the index, then k=99" "$(replaced false)"
is "control: an MVCC snapshot fetches nothing" "1 in the index, then no row" "$(replaced true)"

# 3. One IndexInfo for two indexes. The row at the TID is {1},{2}; the insert means {111} for x and {222} for y.
for shared in true false; do
  must sql -q -v ON_ERROR_STOP=1 -c "set client_min_messages = error" -c "drop table if exists g" -c "create table g(x int[], y int[])" -c "create index gx on g using gin(x) with (fastupdate = off)" \
    -c "create index gy on g using gin(y) with (fastupdate = off)" -c "insert into g values ('{1}', '{2}')" -c "select insert_into_two('g', 'gx', 'gy', '{111}', '{222}', $shared)"
  found=$(for c in x y; do sql -q -c "set enable_seqscan = off" -c "select count(*) from g where $c @> '{222}'"; done | tr '\n' ' ')
  if [ $shared = true ]; then is "one IndexInfo for two indexes: the entry for y lands in the index on x" "1 0 " "$found"; else is "control: one for each: it lands in the index on y" "0 1 " "$found"; fi
done

# 4. ReadBufferExtended with a mode that zeroes the page. The restart empties shared buffers.
must sql -q -v ON_ERROR_STOP=1 -c "create table z(a int)" -c "insert into z values (1), (2), (3)"
for zero in false true; do
  must "$PG_BIN/pg_ctl" -D "$PGD" -l "$WORK/pg.log" -w -m fast restart
  got="$(sql -c "select read_block('z', $zero)") $(sql -c 'select count(*) from z')"
  if [ $zero = true ]; then is "RBM_ZERO_AND_LOCK under AccessShareLock: the page is empty and 3 rows are gone" "t 0" "$got"; else is "control: RBM_NORMAL: the page is read and 3 rows remain" "f 3" "$got"; fi
done
no_crash
lacks "and the server logged no complaint" 'ERROR|WARNING' "$WORK/pg.log"
