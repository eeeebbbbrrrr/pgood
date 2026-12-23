create table t(i int);
insert into t values (1);
create table u as table t;
create sequence s;
select pg_create_physical_replication_slot('unused');
create function hold_and_fail(what int, how int, "where" int, regclass default 't', regclass default 's') returns text language c as :'so';
create function gave() returns text language c as :'so';
create function user_seen_early() returns boolean language c as :'so';
create function page_is_free(regclass) returns boolean language c as :'so';
