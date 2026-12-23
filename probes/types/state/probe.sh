# proves: TYPES-P2, TYPES-P17, TYPES-P1 (sets): a Blood value lives in Postgres memory between calls and is dropped once, after success, a trap, an early LIMIT, a closed cursor or a rescan
# needs: blood pg
# modes: dev release
. "$PROBES/types/common/setup.sh"
define <<'S'
create function grid(int) returns table(n int, t text) as :'so' language c strict;
create function seen_step(internal, text) returns internal as :'so' language c;
create function seen_final(internal) returns bigint as :'so' language c;
create aggregate seen(text) (sfunc = seen_step, stype = internal, finalfunc = seen_final);
create function fib(int) returns setof bigint as :'so' language c strict;
create function states() returns text as :'so' language c;
create function stop_dropping() returns void as :'so' language c;
S

q "a set of rows with NULLs" "10000|6666|row 9998" "select count(*), count(t), max(t) from grid(10000);"
q "aggregate: plain, grouped, no rows, NULLs, and one drop for each state" "\
2
0|1000
1|1000
2|1000
0
parked 4, dropped 4, empty 0" "select seen(v) from (values ('a'), ('b'), (null), ('a')) x(v);
select g % 3 k, seen((g % 1000)::text) from generate_series(1, 30000) g group by 1 order by 1;
select seen(v) from (select ''::text v where false) x;
select states();"
q "as a window function, finish runs again after more rows" "\
1
2
2
3
parked 1, dropped 1, empty 0" "select seen(v) over (order by v rows unbounded preceding) from (values ('a'), ('b'), ('b'), ('c')) x(v); select states();"

big="set work_mem = '1GB'; set hash_mem_multiplier = 1; set enable_sort = off;"
q "300,000 groups at once, each with a live Map" "300000|600000|parked 300000, dropped 300000, empty 0" "$big
create temp table r as select count(*) n, sum(s) s from (select g % 300000 k, seen(g::text) s from generate_series(1, 600000) g group by 1) x;
select n, s, states() from r;"
sql -q -c "${big%;}" -c "explain (costs off) select g % 300000, seen(g::text) from generate_series(1, 600000) g group by 1" > plan
has "that used a hash aggregate" HashAggregate plan

sql -q -c "select seen(v) from (values ('a'), ('trap'), ('b')) x(v)" -c "select states()" -c "select seen(v) from (values ('a')) x(v)" > trap
has "a trap inside a step is an ERROR" "ERROR:  Blood trap: bounds_check in state:ext.Seen.step" trap
has "its state is not dropped twice" "parked 1, dropped 0, empty 1" trap
is "the session goes on" 1 "$(tail -1 trap)"

q "one value per call, to the end" "{0,1,1,2,3,5,8,13,21,34,55,89}|parked 1, dropped 1, empty 0" "select array_agg(f) from fib(12) f \\gset
select :'array_agg', states();"
q "stopped by LIMIT" "0
1
1
parked 1, dropped 1, empty 0" "select fib(50) limit 3; select states();"
q "stopped by closing a cursor" "0
1
parked 1, dropped 1, empty 0" "begin; declare c cursor for select fib(50); fetch 2 from c; close c; select states(); commit;"
q "rescanned, and stopped early each time" "4|parked 4, dropped 4, empty 0" "select count(x.f) from generate_series(1, 4) g, lateral (select fib(g + 5) f limit 1) x \\gset
select :count, states();"
sql -q -c "select fib(1000) limit 1000" -c "select states()" > over
has "a trap in next is an ERROR" "ERROR:  Blood trap: integer_overflow in state:ext.Fib.next" over
has "and its state is not dropped twice" "parked 1, dropped 0, empty 1" over
no_crash

# 200,000 states after a warm-up of the same size. Each owns a Map, so a leak would be 20 MB or more.
growth() { cat > g.sql <<S
$1
create function pg_temp.churn() returns void language plpgsql as \$\$ begin for i in 1..10 loop
  perform count(s) from (select seen(g::text) s from generate_series(1, 20000) g group by g) x; end loop; end \$\$;
select 'x' from pg_temp.churn();
select pg_backend_pid() pid \\gset
\\setenv BPID :pid
\\echo \`awk '/VmRSS/ {print \$2}' /proc/\$BPID/status 2>/dev/null || ps -o rss= -p \$BPID\`
select 'x' from pg_temp.churn();
\\echo \`awk '/VmRSS/ {print \$2}' /proc/\$BPID/status 2>/dev/null || ps -o rss= -p \$BPID\`
S
  sql -q -v so="$PWD/p.so" -f g.sql | awk '/^ *[0-9]+ *$/ {v[++k] = $1} END {printf "%d\n", (v[2] - v[1]) / 1024}'; }
g=$(growth ""); is "200,000 states leave no memory behind" yes "$([ "$g" -lt 8 ] && echo yes || echo "$g MB")"
c=$(growth "select 'x' from stop_dropping();"); is "control: without the drop they do" yes "$([ "$c" -ge 20 ] && echo yes || echo "$c MB")"
note "backend growth after 200,000 aggregate states: $g MB; without the drop callback: $c MB"
