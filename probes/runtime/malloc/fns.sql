create function alloc(bigint) returns bigint language c as :'so';
create function trap(int) returns int language c as :'so';
create function traps(n int) returns void language plpgsql as $$
begin for i in 1..n loop begin perform trap(9); exception when others then null; end; end loop; end $$;
