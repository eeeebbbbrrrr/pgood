create table t(i int);
insert into t values (1);
create table u as table t;
create table v as table t;
create sequence s;
select pg_create_physical_replication_slot('unused');
create function hold_and_fail(what int, how int, place int, regclass default 't', regclass default 's') returns text language c as :'so';
create function all_free(regclass default 't') returns boolean language c as :'so';
create function run_worker() returns boolean language c as :'so';
