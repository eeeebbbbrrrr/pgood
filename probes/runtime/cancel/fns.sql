create function loop(text, int) returns int language c as :'so';
-- What a caller sees who recovers from everything PL/pgSQL lets it recover from.
create function others(kind text, ms int) returns int language plpgsql as $$
begin return loop(kind, ms); exception when others then return 1; end $$;
-- The outcome, and how many milliseconds after the start.
create function outcome(kind text, ms int) returns text language plpgsql as $$
declare t timestamptz := clock_timestamp(); r text;
begin
  begin
    r := case others(kind, ms) when 0 then 'finished' else 'caught by others' end;
  exception when query_canceled then r := 'canceled'; end;
  return r || ' ' || (extract(epoch from clock_timestamp() - t) * 1000)::int;
end $$;
