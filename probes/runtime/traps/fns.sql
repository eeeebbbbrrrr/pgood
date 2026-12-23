create function trap(int) returns int language c as :'so';
create function leaf(int) returns int language c as :'so';
create function recover(text) returns text language c as :'so';
create function trap_in_defer(int) returns int language c as :'so';
create function trap_held(int) returns int language c as :'so';
create function alloc(bigint) returns bigint language c as :'so';
create function defers() returns int language c as :'so';
create function trap_named(int) returns int language c as :'so';
