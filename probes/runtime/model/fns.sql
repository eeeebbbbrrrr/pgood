create function play(text) returns void language c as :'so';
create function said() returns text language c as :'so';
create function play_broken(text) returns void language c as :'so';
create table scripts(script text, want text);
-- Plays a script as one statement, and adds what came out of it at the end.
create function answer(script text) returns text language plpgsql as $$
declare r text := '-';
begin
  begin perform play(script);
  exception when others or query_canceled then
    r := case when sqlstate = '22012' then 'P' when sqlstate = '57014' then 'C' when sqlstate = '22P02' then 'O'
              when sqlerrm like 'Blood trapped, and again%' then 'W' when sqlerrm like 'Blood trap%' then 'T' else sqlerrm end;
  end;
  return said() || ' ' || r;
end $$;
