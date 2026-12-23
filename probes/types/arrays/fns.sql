create function fsum(float8[]) returns float8 as :'so' language c strict;
create function fsum_owned(float8[]) returns float8 as :'so' language c strict;
create function isum(int[]) returns bigint as :'so' language c strict;
create function grow(float8[], float8) returns float8[] as :'so' language c strict;
create function counts() returns text as :'so' language c;
create function form(anyarray) returns text as :'so' language c strict;
create table a(k int, v float8[], w int[]);
insert into a values (1, '{1,2}', '{1,2}'), (2, '{}', '{}'), (3, (select array_agg(g) from generate_series(1, 100) g), (select array_agg(g) from generate_series(1, 100) g)),
  (4, array_fill(1::float8, array[1000]), array_fill(1, array[2000])), (5, '{{1,2},{3,4}}', '{{1,2},{3,4}}');
create table x(v float8[]); alter table x alter v set storage external;
insert into x select array_agg(g) from generate_series(1, 10000) g;
