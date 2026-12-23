# proves: STORE-P1, TYPES-P5: a flat type with a head, two arrays and trailing bytes is read in place by code that holds no unsafe capability; damaged values are errors
# needs: blood pg
# modes: dev release
. "$PROBES/types/common/setup.sh"
define <<'S'
create function store(text) returns bytea as :'so' language c strict;
create function store_get(bytea, bytea) returns bytea as :'so' language c strict;
create function store_get_bytes(bytea, bytea) returns bytea as :'so' language c strict;
create function vec_dot(bytea, bytea) returns float8 as :'so' language c strict;
create function bench(bool, bytea, bytea) returns float8 as :'so' language c strict;
create function counts() returns text as :'so' language c;
create function form(bytea) returns text as :'so' language c strict;
create view pairs as select g, 'key' || (1000 + g) k, 'value ' || g v from generate_series(0, 999) g;
create table s(k int, m bytea);
insert into s values (1, store('a=1,b=,c,dd=four')), (2, (select store(string_agg(k || '=' || v, ',' order by g)) from pairs where g < 40)), (3, (select store(string_agg(k || '=' || v, ',' order by g)) from pairs)), (4, store(''));
create table v(k int, v bytea);
insert into v values (1, '\x03000000000000000000803f0000004000004040'), (2, '\x6400000000000000' || decode(repeat('0000803f', 100), 'hex'));
-- how a lookup ends when byte `at` of the value is changed to `b`
create function outcome(m bytea, at int, b int, bytes bool) returns text language plpgsql as $$
begin
  if bytes then perform store_get_bytes(set_byte(m, at, b), 'key1007'); else perform store_get(set_byte(m, at, b), 'key1007'); end if;
  return 'read';
exception when data_corrupted or internal_error then return 'error'; end $$;
S
lacks "the author's code uses no unsafe capability and no effects" '^[^/]*(Raw|Unsafe|Shim|needs)' src/ext.blood

q "head, two arrays and bytes: in place, and only the value found is copied" \
  "plain|value 7|the argument: detoast 0, unpack 0, flatten 0, alloc 1, copied 7" \
  "select form(m), convert_from(store_get(m, 'key1007'), 'UTF8'), counts() from s where k = 2;"
q "with a 1-byte header: 50 bytes copied to align it, then 4 for the result" "short|four|the aligned copy: detoast 0, unpack 1, flatten 0, alloc 1, copied 54" \
  "select form(m), convert_from(store_get(m, 'dd'), 'UTF8'), counts() from s where k = 1;"
q "the same through [u8], which needs no alignment: never copied" "\
four|the argument: detoast 0, unpack 0, flatten 0, alloc 1, copied 4" "select convert_from(store_get_bytes(m, 'dd'), 'UTF8'), counts() from s where k = 1;"
q "out of line: one detoast" "external|value 999|the detoasted copy: detoast 1, unpack 0, flatten 0, alloc 1, copied 9" \
  "select form(m), convert_from(store_get(m, 'key1999'), 'UTF8'), counts() from s where k = 3;"
q "first, empty, NULL and missing keys, and an empty value" "1||t|t|t" \
  "select convert_from(store_get(m, 'a'), 'UTF8'), convert_from(store_get(m, 'b'), 'UTF8'), store_get(m, 'c') is null, store_get(m, 'zz') is null, (select store_get(m, 'a') is null from s where k = 4) from s where k = 1;"
q "both readers find all 1,000 keys" "1000|1000" \
  "select count(*) filter (where store_get(m, k::bytea) = v::bytea), count(*) filter (where store_get_bytes(m, k::bytea) = v::bytea) from pairs, (select m from s where s.k = 3) s;"

q "a vector: head and elements in place" "\
1|14|the aligned copy: detoast 0, unpack 2, flatten 0, alloc 0, copied 48
2|100|the argument: detoast 0, unpack 0, flatten 0, alloc 0, copied 0" "select k, vec_dot(v, v), counts() from v order by k;"

sql -q -c '\set VERBOSITY verbose' -c "select vec_dot('\\xffffff7f00000000', '\\x0000000000000000')" -c "select store_get('\\x01', 'a')" -c "select store_get('\\xffffff1f0000', 'a')" | grep ERROR > bad
is "a value too short for its head, or for the count in it, is refused before it is read" "\
ERROR:  XX001: flat value is shorter than its elements
ERROR:  XX001: flat value is shorter than its head
ERROR:  XX001: flat value is shorter than its elements" "$(cat bad)"
sql -q -c "select setseed(0.5)" -c "select b, count(*) = 20000, count(*) filter (where o = 'read') > 0, count(*) filter (where o = 'error') > 0
  from (select b, outcome(m, (random() * (length(m) - 1))::int, (random() * 255)::int, b) o from s, generate_series(1, 20000), (values (false), (true)) x(b) where k = 2) y group by b order by b" > mutated
is "20,000 single-byte changes each: read or refused" "f|t|t|t
t|t|t|t" "$(grep '|' mutated)"
no_crash

[ "$MODE" = release ] && note "$(sql -c "select format('one lookup among 40 and 1,000 keys, ns: FlatRef %s and %s, [u8] %s and %s', r[1], r[2], r[3], r[4]) from (select array(select round(bench(b, m, 'key1007')) from (values (false), (true)) x(b), s where k in (2, 3) order by b, k) r) y")"
true
