create function log_hook(int) returns void language c as :'so';
create function seen() returns text language c as :'so';
create function run(text) returns int language c as :'so';
create function finish(text) returns int language c as :'so';
create function depth_on() returns void language c as :'so';
create function depths() returns text language c as :'so';
create function two() returns int language plpgsql as $$ begin raise warning 'first'; raise warning 'second'; return 2; end $$;
create function boom(i int) returns int language plpgsql as $$ begin if i = 0 then return 1/0; end if; return (select boom(i - 1)); end $$;
