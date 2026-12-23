create table t(i int);
create function nested(text) returns text language c as :'so';
create function left_open() returns int language c as :'so';
create function dropped_inside() returns int language c as :'so';
create function trap_inside(int) returns int language c as :'so';
create procedure commit_then_trap(int) language c as :'so';
create function under_lock() returns int language c as :'so';
create function was_held() returns int language c as :'so';
create function traps(n int) returns text language plpgsql as $$
declare c int := 0;
begin
  for i in 1..n loop
    begin perform trap_inside(9); exception when internal_error then c := c + 1; end;
  end loop;
  return c || ' caught, ' || frame_state();
end $$;
