\set VERBOSITY verbose
create function finally_fixed() returns int language c as :'so';
create function log_fixed() returns int language c as :'so';
create function kept() returns text language c as :'so';
create procedure commit_then_trap(bool) language c as :'so';
create function holding(oid, bool) returns text language c as :'so';
create function holdoff() returns int language c as :'so';
create function swallow(bool) returns text language c as :'so';
create function depth_on() returns void language c as :'so';
create function depths() returns text language c as :'so';
\echo C3 finally: want 22012 original
select finally_fixed();
\echo C3 emit_log: want two warnings, then 2
select log_fixed();
\echo C4 kept: want live=1 after_reset=0 after_reuse=0
select kept();
\echo M4 holdoff: page and lwlock above before; then 0 after a failure under a lock
select holding('pg_class'::regclass, false);
select holding('pg_class'::regclass, true);
select holdoff();
\echo M1 cancel, fixed: want 57014
set statement_timeout = '200ms';
select swallow(true);
\echo M1 control: swallowed
select swallow(false);
reset statement_timeout;
\echo M3 depth after a nested error: want finally=1 (this query)
select depth_on();
create function boom(i int) returns int language plpgsql as $$ begin if i = 0 then return 1/0; end if; return (select boom(i - 1)); end $$;
select boom(2);
select depths();
\echo M2 fixed: want the error, then a healthy session
call commit_then_trap(true);
select 'healthy';
\echo M2 control: session stuck
call commit_then_trap(false);
select 'healthy';
rollback;
