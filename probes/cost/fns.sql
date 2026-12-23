create function b_id(int, int) returns int language c strict as :'so';
create function b_add(int, int) returns int language c strict as :'so';
create function b_text(text, int) returns int language c strict as :'so';
create function b_typlen(oid, int) returns int language c strict as :'so';
create function b_calls(int, int) returns int language c strict as :'so';
create function b_owned(int, int) returns int language c strict as :'so';
create function c_id(int, int) returns int language c strict as :'so';
create function c_add(int, int) returns int language c strict as :'so';
create function c_text(text, int) returns int language c strict as :'so';
create function c_typlen(oid, int) returns int language c strict as :'so';
create function c_calls(int, int) returns int language c strict as :'so';
create function c_owned(int, int) returns int language c strict as :'so';
create function bench(regprocedure, anyelement, int, int) returns float8 language c as :'so';
create table r(f text, how text, ns float8);
-- A whole query over a million rows, in ns per row.
create function query(q text) returns float8 language plpgsql as $$
declare s timestamptz := clock_timestamp();
begin execute q; return extract(epoch from clock_timestamp() - s) * 1e3; end $$;
