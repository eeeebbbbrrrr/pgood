create function names(int8) returns text as :'so' language c;
create function insert_then_count(int) returns int8 as :'so' language c;
create function only_query(int) returns int8 as :'so' language c;
create function batches(int8) returns text as :'so' language c;
create function fail_open(int) returns int8 as :'so' language c;
create table places (id int8, name text);
insert into places values (1, 'one'), (2, 'zwei'), (3, null), (4, 'quatre');
create table t (x int);
