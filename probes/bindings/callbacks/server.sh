# One server and one mode: sourced by probe.sh in a subshell, with x and m set.
v=${x%%|*}; export PG_BIN=${x##*|} PG_MAJOR=${v%%[!0-9]*} MODE=$m WORK=$ROOT/$v$m
mkdir -p "$WORK/src"; ln -s "$ROOT/bindgen" "$WORK/bindgen"; cd "$WORK/src" || exit; trap pg_down EXIT
for f in ext headers rules statics constants fns.sql other.c chain.c chain-only.blood; do cp -R "$TOP/$f" .; done
if [ "$PG_MAJOR" -ge 19 ]; then      # one more parameter, and an enum for an int; the tool gates such lines with @pg.only (00, section 6.3)
  sed -i.bak -e '/fn planner_hook/s/, cx: /, es: Option<view pg.ExplainState>, cx: /' -e '/planner_hook_next/s/, cx)/, es, cx)/' -e "s/lock: i32/lock: u32/" ext/src/ext.blood; rm ext/src/*.bak; fi
c_library() { local o=$1 c=$2; shift 2; shim "$o.o" "$c" "$@"; EXPORTS= link_so "$o.so" "$o.o"; }
c_library other other.c; c_library c-chain chain.c; c_library c-guarded chain.c -DGUARDED
JOIN="$TOP/$v.claims $TOP/$v.blood" OWN=ext.Own MEMBERS=ext
SETTINGS="autovacuum=off
shared_preload_libraries='$PWD/other.so,$PWD/rt.so'"
. "$PROBES/runtime/common/build.sh"
note "of $(grep -c '^    fn .*{' ext/src/joined.blood) operations over pgsys, $(grep -c . joined.log) are not joined: $(sed 's/^join: //; s/:.*//' joined.log | tr '\n' ' ')"
kinds() { awk '/^entry_/ { sub(/\(.*/, ""); sub(/^entry_/, ""); e = $0 } /\tPGOOD_/ { sub(/\(.*/, ""); print $1, e }' "$1" | sort; }
is "the contract, not a list, says which entry may raise" "PGOOD_CALLBACK IndexAmRoutine_amvalidate" "$(kinds joined.c | grep -v '^PGOOD_ENTER ')"
sed '/^{"callback":"ExecutorStart_hook"/s/"error":"may"/"error":"must not"/' "$TOP/$v.claims" > other.claims
is "control: with another contract, the hook gets the other entry" "PGOOD_CALLBACK ExecutorStart_hook" "$(JOIN="other.claims $TOP/$v.blood" join c | kinds - | grep ' ExecutorStart_hook')"
sed 's/^entry_ExecutorStart_hook(QueryDesc \*a1, int a2)/entry_ExecutorStart_hook(QueryDesc *a1, bool a2)/; s/entry_ExecutorStart_hook(QueryDesc \*a1, int a2);/entry_ExecutorStart_hook(QueryDesc *a1, bool a2);/' entries.c > wrong.c
rejects "control: C refuses an entry that does not have the type of the hook" "incompatible function pointer" clang $FLAGS -c -o wrong.o wrong.c

# t MODE 'STATEMENT' : what the statement says when the callback fails that way, then whether the session still works
t() { OUT=$(q 'set enable_seqscan = off' 'set enable_bitmapscan = off' "select set_mode($1)" "$2" 'select 6 * 7' 'select frame_state()' | grep -v '^LOCATION'); echo "$OUT" | sed '1{/^$/d;}' | tr '\n' '|'; }
GOOD="42|$CLEAN|"
fails_three_ways() { local w; case $1 in *0) w=${1%0} ;; esac
  is "$2: a Postgres error" "ERROR:  22012: division by zero|$GOOD" "$(t ${w}1 "$3")"
  is "$2: a trap" "ERROR:  XX000: Blood trap: bounds_check|$GOOD" "$(t ${w}2 "$3" | sed 's/ in [^|]*//')"
  is "$2: the author's error" "ERROR:  P0001: the author gave up|$GOOD" "$(t ${w}3 "$3")"; }
is "both hooks run, and the query" "1|2002|$GOOD" "$(q 'select set_mode(0)' 'select 1' 'select calls()' 'select 6 * 7' 'select frame_state()' | sed 1d | tr '\n' '|')"
fails_three_ways 00 "ExecutorStart, before the rest" 'select 1'
fails_three_ways 10 "ExecutorStart, after the rest" 'select 1'
fails_three_ways 20 "planner, before the rest" 'select 1'
fails_three_ways 30 "planner, after the rest" 'select 1'
cat > loop.sql <<'Q'
do $$ declare n int := 0; begin
  for i in 1..300 loop
    begin perform set_mode((array[1, 2, 3, 11, 12, 13, 21, 22, 23, 31, 32, 33])[i % 12 + 1]); execute 'select ' || i; exception when others then n := n + 1; end;
  end loop; raise notice '% failed', n; end $$;
select frame_state();
Q
is "300 failures, each caught in a subtransaction" "NOTICE: 300 failed $CLEAN" "$(echo $(sql -q -f loop.sql | plain))"

# Another extension on the same hooks, inside ours and around it.
pair() { q "select set_mode($1), other_fail($2)" 'select 1' 'select calls() - other_seen(false)' 'select other_seen(true)' 'select inside()' 'select frame_state()' | grep -v '^LOCATION' | sed 1d | tr '\n' '|'; }
must sql -c "create function other_fail(int) returns void language c as '$PWD/other.so'; create function other_seen(bool) returns int language c as '$PWD/other.so'; create function chain_ns(int) returns float8 language c as '$PWD/other.so'"
restart() { pg_down fast; echo "shared_preload_libraries='$1'" >> "$PGD/postgresql.conf"; must "$PG_BIN/pg_ctl" -D "$PGD" -l "$WORK/pg.log" -w start; }
END="0|$CLEAN|"
for order in "$PWD/other.so,$PWD/rt.so" "$PWD/rt.so,$PWD/other.so"; do
  case $order in "$PWD/other"*) at="the other hook inside ours" in=1 ;; *) at="the other hook around ours" in= ;; esac; restart "$order"
  is "$at: neither misses a query" "1|1|0|$END" "$(pair 0 0 | sed 's/^1|[0-9]*|/1|1|/')"
  is "$at: its error goes through" "ERROR:  XX000: the other extension failed last|0|$END" "$(pair 0 2 | sed -E 's/^([^|]*)\|-?[0-9]+\|/\1|/')"
  is "$at: our error before it is $([ $in ] && echo never seen by it || echo seen by it)" "ERROR:  P0001: the author gave up|$([ $in ] && echo 0 || echo 1)|$END" "$(pair 3 0 | sed -E 's/^([^|]*)\|-?[0-9]+\|/\1|/')"
done

must sql -v ON_ERROR_STOP=1 -c 'create access method list type index handler am_handler' -c 'create operator class int4_list default for type int4 using list as operator 1 =(int4, int4)' \
  -c 'create table t as select i % 100 as k, i from generate_series(1, 2000) i' -c 'insert into t values (null, 0)'
fails_three_ways 40 "a row of an index build" 'create index t_k on t using list(k)'
must sql -c 'create index t_k on t using list(k)'
is "the index has every row but the NULL" 2000 "$(q "select reltuples from pg_class where relname = 't_k'")"
is "an index scan finds the rows" "Aggregate|  ->  Index Scan using t_k on t|        Index Cond: (k = 7)|$GOOD" "$(t 0 'explain (costs off) select sum(i) from t where k = 7')"
is "and an insert adds one" "20 19140|21 19141|$CLEAN" "$(q 'set enable_seqscan = off' 'set enable_bitmapscan = off' "select count(*) || ' ' || sum(i) from t where k = 7" 'insert into t values (7, 1)' "select count(*) || ' ' || sum(i) from t where k = 7" 'select frame_state()' | tr '\n' '|' | sed 's/|$//')"
fails_three_ways 50 "a step of an index scan" 'select count(*) from t where k = 7'
validate="select amvalidate(oid) from pg_opclass where opcname = 'int4_list'"
is "a callback that may not raise: no error" "t|$GOOD" "$(t 0 "$validate")"
is "a callback that may not raise: a Postgres error is a warning" "WARNING:  22012: division by zero|f|$GOOD" "$(t 61 "$validate")"
is "a callback that may not raise: so is a trap" "WARNING:  XX000: Blood trap: bounds_check|f|$GOOD" "$(t 62 "$validate" | sed 's/ in [^|]*//')"
no_crash
lacks "no lock, pin or cache reference was left" "still held|leaked|leak:|not closed" "$WORK/pg.log"

sed -i.bak '/fn amvalidate/s/-> bool {/-> bool fails { pgood.Error } {/' ext/src/ext.blood
rejects "Blood refuses an author who lets an error out of it" "type_mismatch: amvalidate" blood check ext
mv ext/src/ext.blood.bak ext/src/ext.blood

# The cost of a hook that only chains: the same chain below it, one more hook on top.
[ "$MODE" = release ] || exit 0
awk 'NR == FNR { new = new $0 "\n"; next } /^pub layer OnStart/ { printf "%s", new; skip = 1 } !skip; /^}/ { skip = 0 }' chain-only.blood ext/src/ext.blood > e; mv e ext/src/ext.blood
library blood-chain.so; restart ''
ns() { for i in 1 2 3 4 5; do sql -q -c "load '$PWD/other.so'" ${1:+-c "load '$PWD/$1.so'"} -c 'select chain_ns(10000000)' | tail -1; done | sort -n | head -1; }
none=$(ns) c=$(ns c-chain) g=$(ns c-guarded) b=$(ns blood-chain)
note "$(awk -v n="$none" -v c="$c" -v g="$g" -v b="$b" 'BEGIN { printf "one more ExecutorStart hook that only chains: C %.1f ns, C with PG_TRY %.1f ns, Blood %.1f ns", c - n, g - n, b - n }')"
awk -v b="$b" -v n="$none" 'BEGIN { exit !(b - n > 0 && b - n < 1000) }' && ok "the measured calls ran" || bad "the measured calls ran" "$none $c $g $b"
