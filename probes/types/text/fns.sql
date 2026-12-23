create function add_opt(int, int) returns int as :'so' language c;
create function label(text) returns text as :'so' language c strict;
create function dist1(point) returns float8 as :'so' language c strict;
create function str_len(text) returns int as :'so' language c strict;
create function owned_len(text) returns int as :'so' language c strict;
create function text_len(text) returns int as :'so' language c strict;
create function text_len_twice(text) returns int as :'so' language c strict;
create function same(text) returns text as :'so' language c strict;
create function pick(text, text, bool) returns text as :'so' language c strict;
create function counts() returns text as :'so' language c;
create function form(text) returns text as :'so' language c strict;
create table s(k int, pad bool default true, v text, e text);   -- pad puts short values on odd addresses
alter table s alter e set storage external;
insert into s(k, v) values (1, ''), (2, 'x'), (3, repeat('é', 60)), (4, repeat('abc', 400)), (5, repeat('q', 10000)), (6, repeat('0123456789', 300000));
insert into s(k, e) values (7, repeat('0123456789', 64000));
create view t as select k, coalesce(v, e) v from s;
create table pts(pad bool, p point); insert into pts values (true, '(1.5,2)');
