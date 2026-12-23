create function finally_hook(fixed bool) returns int language c as :'so';
create function log_messages(fixed bool) returns int language c as :'so';
create function kept() returns text language c as :'so';
create function depth_on() returns void language c as :'so';
create function depths() returns text language c as :'so';
create function boom(i int) returns int language plpgsql as $$
begin if i = 0 then return 1/0; end if; return (select boom(i - 1)); end $$;
