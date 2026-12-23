create function text_work(bytea, int) returns bigint as :'so' language c strict;
create function overread(bytea) returns int as :'so' language c strict;
create function outcome(b bytea, what int) returns text language plpgsql as $$
begin perform text_work(b, what); return 'answer'; exception when internal_error then return 'trap'; end $$;
create function noise(n int, kind int) returns bytea language sql volatile as $$
  select string_agg(set_byte('\x00', 0, case kind when 0 then (random() * 255)::int            -- anything
    when 1 then 192 + (random() * 63)::int                                                      -- only lead bytes
    else (array[32, 97, 128, 191, 195, 224, 237, 240, 244, 255])[1 + (random() * 9)::int] end), '') from generate_series(1, n) $$;
