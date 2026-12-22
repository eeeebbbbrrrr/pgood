\set VERBOSITY verbose
create function read_all() returns text as :'so' language c parallel safe;
create function scoped(int) returns text as :'so' language c;
create function change_count() returns int8 as :'so' language c;
create function stale_dir() returns bool as :'so' language c;
\echo '-- defaults, the configuration file, then SET'
select read_all();
set probe.rows = 20; set probe.ratio = 0.25; set probe.loud = on; set probe.dir = '/set'; select read_all();
\echo '-- refused by the range, by the check, by a trap in the check; the old value stays'
set probe.rows = 101; set probe.dir = 'relative'; set probe.dir = '/trap'; show probe.dir;
\echo '-- the check also runs in a parallel worker as it starts'
set :force = on; select read_all(); reset :force;
\echo '-- the assign hook only counts, and a rollback counts too'
select change_count() > 0; begin; set probe.rows = 30; rollback; select change_count();
\echo '-- changed for one closure: returns, Postgres error, trap, author error. Restored each time'
select scoped(0); select read_all();
select scoped(1); select read_all();
select scoped(2); select read_all();
select scoped(3); select read_all();
do $$ declare c int := 0; begin for i in 1..3000 loop begin perform scoped(i % 4); exception when others then c := c + 1; end; end loop; raise notice 'caught %', c; end $$;
select read_all();
\echo '-- control: without a scope the change outlives the function'
select scoped(4) is not null; show probe.rows;
