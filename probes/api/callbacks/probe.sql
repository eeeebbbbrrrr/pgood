\set VERBOSITY verbose
\echo '-- lock: works; Postgres error, trap, author error under the lock; works again'
select bump(0), holdoff();
select bump(1); select bump(2); select bump(3);
select bump(0), holdoff();
select fails(5000, 'select bump(1)', 0), fails(5000, 'select bump(2)', 0), fails(5000, 'select bump(3)', 0);
select bump(0), holdoff();
\echo '-- hook: fails before the chain in three ways, then after it'
set probe.mode = 11; select 'unseen'; set probe.mode = 12; select 'unseen'; set probe.mode = 13; select 'unseen';
set probe.mode = 21; select 'unseen'; set probe.mode = 22; select 'unseen'; set probe.mode = 23; select 'unseen';
set probe.mode = 0; select 'seen';
\echo '-- hook: an error from Postgres further down the chain'
set role nobody_much; select * from secret; reset role;
\echo '-- scan: whole, cut short, then failing at row 5 in three ways; no state is left'
select count(*), max(v) from ft; select v from ft limit 2;
set probe.mode = 31; select count(*) from ft; set probe.mode = 32; select count(*) from ft; set probe.mode = 33; select count(*) from ft;
set probe.mode = 0; select live_states();
\echo '-- more scans than the table has slots, three in four failing'
select fails(70000, 'select count(*) from ft', 0, 31, 32, 33), live_states();
select count(*) from ft;
\echo '-- control: a state freed only by EndForeignScan is left behind by an error'
set probe.drop_at_end = on; select count(*) from ft; select live_states();
set probe.mode = 31; select count(*) from ft; set probe.mode = 0; select live_states();
\echo '-- worker: 200 rounds, half failing, then stops when asked'
select launch(1, -1, :'so');
call until($$exists (select from worker_log where what like 'ok %')$$);
select count(*) from worker_log where what like 'round %'; select what from worker_log where what like 'ok %';
select count(pg_terminate_backend(pid)) from pg_stat_activity where backend_type = 'probe worker 1';
call until($$not exists (select from pg_stat_activity where backend_type = 'probe worker 1')$$);
\echo '-- workers that end badly: trap, trap in a transaction, Postgres error, trap holding the lock'
select launch(2, -1, :'so'); select launch(3, -1, :'so'); select launch(4, -1, :'so'); select launch(5, -1, :'so');
select count(*) from worker_log where what like 'rolled back%';
select bump(0) > 0 as lock_is_free;
