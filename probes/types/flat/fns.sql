create function store(text) returns bytea as :'so' language c strict;
create function store_get(bytea, bytea) returns bytea as :'so' language c strict;
create function store_get_bytes(bytea, bytea) returns bytea as :'so' language c strict;
create function vec_dot(bytea, bytea) returns float8 as :'so' language c strict;
create function bench(bool, bytea, bytea) returns float8 as :'so' language c strict;
create function counts() returns text as :'so' language c;
create function form(bytea) returns text as :'so' language c strict;
create view pairs as select g, 'key' || (1000 + g) k, 'value ' || g v from generate_series(0, 999) g;
create table s(k int, m bytea);
insert into s values (1, store('a=1,b=,c,dd=four')), (2, (select store(string_agg(k || '=' || v, ',' order by g)) from pairs where g < 40)), (3, (select store(string_agg(k || '=' || v, ',' order by g)) from pairs)), (4, store(''));
create table v(k int, v bytea);
insert into v values (1, '\x03000000000000000000803f0000004000004040'), (2, '\x6400000000000000' || decode(repeat('0000803f', 100), 'hex'));
-- how a lookup ends when byte `at` of the value is changed to `b`
create function outcome(m bytea, at int, b int, bytes bool) returns text language plpgsql as $$
begin
  if bytes then perform store_get_bytes(set_byte(m, at, b), 'key1007'); else perform store_get(set_byte(m, at, b), 'key1007'); end if;
  return 'read';
exception when data_corrupted or internal_error then return 'error'; end $$;
