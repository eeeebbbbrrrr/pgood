\set VERBOSITY verbose
create function names(int8) returns text as :'so' language c;
create function insert_then_count(int) returns int8 as :'so' language c;
create function only_query(bool) returns bool as :'so' language c;
create function batches(int8) returns text as :'so' language c;
create function fail_open(int) returns int8 as :'so' language c;
create table places (id int8, name text);
insert into places values (1, 'one'), (2, 'zwei'), (3, null), (4, 'quatre');
create table t (x int);
\echo '-- texts borrowed from SPI, then copied so they outlive finish'
select names(2);
\echo '-- insert then count, by the rule: the function sees its own row'
begin; select insert_then_count(0); rollback;
\echo '-- control: a fixed read-only flag does not see it'
begin; select insert_then_count(1); rollback;
\echo '-- inside a subtransaction, by pgrx''s test of the XID; then by a test of the whole transaction'
begin; select insert_then_count(2); rollback;
begin; select insert_then_count(3); rollback;
\echo '-- the flag: read-only at first, not after a write anywhere in the transaction'
begin; select only_query(false); insert into t values (1); select only_query(false); rollback;
\echo '-- so query refuses a write until something else has written'
select only_query(true);
begin; insert into t values (1); select only_query(true); rollback;
\echo '-- cursor batches'
select batches(300);
\echo '-- fail with the connection open: Postgres error, author, trap'
select fail_open(1); select fail_open(2); select fail_open(3); select fail_open(0);
do $$ declare c int := 0; begin for i in 1..15000 loop begin perform fail_open(1 + i % 3); exception when others then c := c + 1; end; end loop; raise notice 'caught %', c; end $$;
select fail_open(0), names(4);
