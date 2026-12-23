create function deep(bigint, bool) returns bigint language c as :'so';
create function wide(bigint) returns bigint language c as :'so';
create function through_sql(int) returns int language c as :'so';
create function defers_missing() returns int language c as :'so';
