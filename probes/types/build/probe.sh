# proves: TYPES-P3, TYPES-P14: results are built in Postgres memory with no copy, by positional writes, a lent slice or a builder; a failure or trap half way is an ERROR
# needs: blood pg
# modes: dev release
. "$PROBES/types/common/setup.sh"
define <<'S'
create function add_fill(float8[], float8[]) returns float8[] as :'so' language c strict;
create function add_set(float8[], float8[]) returns float8[] as :'so' language c strict;
create function add_vec(float8[], float8[]) returns float8[] as :'so' language c strict;
create function half(int) returns float8[] as :'so' language c strict;
create function initials(text, int) returns text as :'so' language c strict;
create function ints(int) returns int[] as :'so' language c strict;
create function points(int) returns point[] as :'so' language c strict;
create function counts() returns text as :'so' language c;
create function caught(f text, a float8[], b float8[], n int) returns int language plpgsql as $$
declare c int := 0; r float8[]; begin
  for i in 1..n loop begin
    if f = 'fill' then r := add_fill(a, b); else r := add_set(a, b); end if;
  exception when others then c := c + 1; end; end loop; return c; end $$;
S
n1="-: detoast 0, unpack 0, flatten 0, alloc 1, copied"
arr="(select array_agg(g::float8) from generate_series(1, 200) g)"     # large enough to have a 4-byte header in any case
for f in add_fill add_set; do
  q "$f: right, one allocation, nothing copied" "t|$n1 0" "select $f(a, a) = (select array_agg(2 * g::float8) from generate_series(1, 200) g), counts() from (select $arr a offset 0) x;"
  q "$f: empty" "{}" "select ('{}'::float8[] || $f('{}', '{}'));"
done
q "control: returning a Vec copies all of it" "t|$n1 1600" "select add_vec(a, a) = (select array_agg(2 * g::float8) from generate_series(1, 200) g), counts() from (select $arr a offset 0) x;"
q "fill for int4 and point" "{0,1,2,3}|{\"(0,0.5)\",\"(1,0.5)\"}" "select ints(4), points(2);"
q "elements never written are zero" "{1,1,0,0}" "select half(4);"

q "builder with enough room: one allocation, only the text is copied" "PgibB|$n1 5" "select initials('Postgres  grows in big Blocks', 16), counts();"
q "builder that grows" "PgibB|-: detoast 0, unpack 0, flatten 0, alloc 3, copied 5" "select initials('Postgres grows in big Blocks', 1), counts();"

q "failure while filling" "ERROR:  two is refused" "\\set VERBOSITY terse
select add_fill('{1,2}', '{1,2}');"
sql -q -c "select add_fill('{1,2,3}', '{1,2,3}')" -c "select add_set('{1,2,3}', '{1,2,3}')" > traps
has "a write past the end of the slice traps, and is an ERROR" "ERROR:  Blood trap: bounds_check in build:ext.add_fill.*index 7 out of bounds for len 3" traps
has "a positional write past the end traps, and is an ERROR" "ERROR:  Blood .*(assert|requires)" traps
q "200,000 failures and 20,000 traps, caught in one session" "200000|20000|20000|{2}" \
  "select caught('fill', '{1,2}', '{1,2}', 200000), caught('fill', '{1,2,3}', '{1,2,3}', 20000), caught('set', '{1,2,3}', '{1,2,3}', 20000), add_fill('{1}', '{1}');"
no_crash

if [ "$MODE" = release ]; then
  sql -q -v so="$PWD/p.so" > times <<'S'
create function bench(float8[], int, int) returns float8[] as :'so' language c strict;
select format('adding two float8[%s], ns per element beyond allocating the result: positional %s, lent slice %s, Vec and copy %s, C %s; allocating and zeroing %s', n,
    round((r[1] - r[5])::numeric, 2), round((r[2] - r[5])::numeric, 2), round((r[3] - r[5])::numeric, 2), round((r[4] - r[5])::numeric, 2), round(r[5]::numeric, 2))
  from (values (100, 10000), (1000, 2000), (10000, 200), (1000000, 3)) s(n, reps), lateral (select bench((select array_agg(g::float8) from generate_series(1, n) g), n, reps) r) x;
S
  while read -r l; do note "$l"; done < times
fi
