CREATE FUNCTION greet(text) RETURNS text AS :'so' LANGUAGE c STRICT;
CREATE FUNCTION child(text) RETURNS bigint AS :'so' LANGUAGE c STRICT;
CREATE FUNCTION guarded(text) RETURNS bigint AS :'so' LANGUAGE c STRICT;
CREATE FUNCTION run(text) RETURNS bigint AS :'so' LANGUAGE c STRICT;
CREATE FUNCTION trap(bigint) RETURNS bigint AS :'so' LANGUAGE c STRICT;
CREATE FUNCTION deletes_n() RETURNS bigint AS :'so' LANGUAGE c STRICT;
\set VERBOSITY verbose
select greet('Ann'), length(greet(repeat('x',100000))), child('AB'), deletes_n();
create temp table t(v text); insert into t values (repeat('abc',200000)); select length(greet(v)) , child(v) from t;
\echo expect 777 777 0
select guarded('select 1/0'), guarded('select trap(99)'), guarded('select run(''select 1/0'')');
select guarded('select * from generate_series(1,5)'), run('select trap(1)');
\echo expect 22012 then XX000
select run('select run(''select 1/0'')');
select run('select trap(99)');
\echo trap inside a Blood-opened subxact caught by plpgsql: expect survived t
do $$ declare c int:=0; begin create temp table s(i int); for i in 1..2000 loop begin insert into s values (i); perform trap(99); exception when others then c:=c+1; end; end loop; raise notice 'caught % rows %', c, (select count(*) from s); end $$;
do $$ declare c int:=0; begin for i in 1..20000 loop begin perform run('select 1/0'); exception when others then c:=c+1; end; end loop; raise notice 'caught %', c; end $$;
select sum(total_bytes)/1024 as kb from pg_backend_memory_contexts;
select count(*) from pg_backend_memory_contexts where name in ('child','pgood error');
select 'alive', greet('still');
