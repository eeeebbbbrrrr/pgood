create table t(i int);
create function run(text) returns int language c as :'so';
create function swallow(text) returns int language c as :'so';
create function many(text, int) returns text language c as :'so';
create function first(int) returns int language c as :'so';
create function cleanups(int) returns int language c as :'so';
create function raise_it(text) returns int language c as :'so';
create function defers() returns int language c as :'so';
