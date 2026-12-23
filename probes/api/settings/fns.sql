create function read_all() returns text as :'so' language c parallel safe;
create function scoped(int) returns text as :'so' language c;
create function change_count() returns int as :'so' language c;
create function stale_dir() returns int as :'so' language c;
create function many(n int) returns int language plpgsql as $$
declare c int := 0; begin for i in 1..n loop begin perform scoped(i % 4); exception when others then c := c + 1; end; end loop; return c; end $$;
