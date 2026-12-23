create function bare(int) returns int language c strict as :'so';
create function noop(int) returns int language c strict as :'so';
create function armed(int) returns int language c strict as :'so';
create function guarded(int) returns int language c strict as :'so';
create function release(int) returns int language c strict as :'so';
create function nothrow(int) returns int language c strict as :'so';
create function checks(int) returns int language c strict as :'so';
-- Best of five, in nanoseconds per item.
create function ns(q text, n int) returns numeric language plpgsql as $$
declare t timestamptz; best float8 := 'infinity';
begin
  for i in 1..5 loop
    t := clock_timestamp(); execute q;
    best := least(best, extract(epoch from clock_timestamp() - t) * 1e9 / n);
  end loop;
  return round(best::numeric, 1);
end $$;
create function drive(regprocedure, bigint) returns bigint language c strict as :'so';
create function calls(int) returns int language c strict as :'so';
