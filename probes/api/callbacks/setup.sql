create function bump(int) returns int8 as :'so' language c;
create function holdoff() returns int8 as :'so' language c;
create function live_states() returns int8 as :'so' language c;
create function launch(kind int, restart int, lib text) returns void as :'so' language c;
create function fdw_handler() returns fdw_handler as :'so' language c;
create foreign data wrapper w handler fdw_handler; create server s foreign data wrapper w;
create foreign table ft (v int8) server s;
create table worker_log (what text);
create table secret (x int); create role nobody_much;
-- Runs a statement N times, with probe.mode set to each of the given modes in turn, and counts the failures.
create function fails(n int, stmt text, variadic modes int[]) returns int language plpgsql as $$
declare c int := 0; begin
  for i in 1..n loop
    begin perform set_config('probe.mode', modes[1 + i % cardinality(modes)]::text, true); execute stmt;
    exception when others then c := c + 1; end;
    perform set_config('probe.mode', '0', true);
  end loop; return c; end $$;
-- Waits up to 20 seconds for a condition.
create procedure until(cond text) language plpgsql as $$ declare ok bool; begin
  for i in 1..400 loop execute 'select ' || cond into ok; commit; if ok then return; end if; perform pg_sleep(0.05); end loop;
  raise 'never became true: %', cond; end $$;
