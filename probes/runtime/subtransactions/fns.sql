create table t(i int);
create function nested(text) returns text language c as :'so';
create function dropped_inside() returns int language c as :'so';
create function trap_open(int) returns int language c as :'so';
create procedure commit_then_trap(int) language c as :'so';
create function c_open(int) returns int language c as :'so';
create function caught(f text, n int) returns text language plpgsql as $$
declare c int := 0;
begin
  for i in 1..n loop
    begin execute format('select %s(9)', f); exception when internal_error then c := c + 1; end;
  end loop;
  return c || ' caught, ' || frame_state();
end $$;
