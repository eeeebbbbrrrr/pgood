create function add(int, int) returns int as :'so' language c strict;
create function pick(int) returns int as :'so' language c strict;
create function memory_setting() returns int as :'so' language c strict;
create function context_name() returns text as :'so' language c strict;
create function caught(n int, trap bool) returns int language plpgsql as $$
declare c int := 0; begin
for i in 1..n loop begin
  if trap then perform pick(99); else perform add(2147483647, 1); end if;
exception when others then c := c + 1; end; end loop; return c; end $$;
