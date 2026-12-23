create function add_fill(float8[], float8[]) returns float8[] as :'so' language c strict;
create function add_set(float8[], float8[]) returns float8[] as :'so' language c strict;
create function add_vec(float8[], float8[]) returns float8[] as :'so' language c strict;
create function half(int) returns float8[] as :'so' language c strict;
create function initials(text, int) returns text as :'so' language c strict;
create function ints(int) returns int[] as :'so' language c strict;
create function points(int) returns point[] as :'so' language c strict;
create function counts() returns text as :'so' language c;
create function caught(f text, a float8[], b float8[], n int) returns int language plpgsql as $$
declare c int := 0; r float8[]; begin
  for i in 1..n loop begin
    if f = 'fill' then r := add_fill(a, b); else r := add_set(a, b); end if;
  exception when others then c := c + 1; end; end loop; return c; end $$;
