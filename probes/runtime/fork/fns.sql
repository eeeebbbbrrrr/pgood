create function add(int) returns bigint language c as :'so';
create function run(text) returns int language c as :'so';
create function trap(int) returns int language c as :'so';
create function postmaster() returns text language c as :'so';
