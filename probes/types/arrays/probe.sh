# proves: TYPES-P1, TYPES-P11 (part): [f64] and [i32] are views of array contents, inline or expanded; when PL/pgSQL lets a function grow an array in place
# needs: blood pg
# modes: dev release
. "$PROBES/types/common/setup.sh"
define <<'S'
create function fsum(float8[]) returns float8 as :'so' language c strict;
create function fsum_owned(float8[]) returns float8 as :'so' language c strict;
create function isum(int[]) returns bigint as :'so' language c strict;
create function grow(float8[], float8) returns float8[] as :'so' language c strict;
create function counts() returns text as :'so' language c;
create function form(anyarray) returns text as :'so' language c strict;
create table a(k int, v float8[], w int[]);
insert into a values (1, '{1,2}', '{1,2}'), (2, '{}', '{}'), (3, (select array_agg(g) from generate_series(1, 100) g), (select array_agg(g) from generate_series(1, 100) g)),
  (4, array_fill(1::float8, array[1000]), array_fill(1, array[2000])), (5, '{{1,2},{3,4}}', '{{1,2},{3,4}}');
create table x(v float8[]); alter table x alter v set storage external;
insert into x select array_agg(g) from generate_series(1, 10000) g;
S

q "[f64]: in place with a 4-byte header, one small copy to align a 1-byte header" "\
1|short|3|the aligned copy: detoast 0, unpack 1, flatten 0, alloc 0, copied 40
2|short|0|the aligned copy: detoast 0, unpack 1, flatten 0, alloc 0, copied 16
3|plain|5050|the argument: detoast 0, unpack 0, flatten 0, alloc 0, copied 0
4|compressed|1000|the detoasted copy: detoast 1, unpack 0, flatten 0, alloc 0, copied 0
5|short|10|the aligned copy: detoast 0, unpack 1, flatten 0, alloc 0, copied 64" "select k, form(v), fsum(v), counts() from a order by k;"
q "[f64] out of line: one detoast" "external|50005000|the detoasted copy: detoast 1, unpack 0, flatten 0, alloc 0, copied 0" "select form(v), fsum(v), counts() from x;"
q "[i32]: the same" "\
1|3|the aligned copy: detoast 0, unpack 1, flatten 0, alloc 0, copied 32
3|5050|the argument: detoast 0, unpack 0, flatten 0, alloc 0, copied 0" "select k, isum(w), counts() from a where k in (1, 3) order by k;"
q "control: an owned copy is recognized as one" "5050|elsewhere: detoast 0, unpack 0, flatten 0, alloc 0, copied 0" "select fsum_owned(v), counts() from a where k = 3;"
q "an array with a NULL is an error, not a zero" "ERROR:  array must not contain nulls" "\\set VERBOSITY terse
select fsum('{1,null}');"

loop() { echo "do \$\$ declare a $1[] := array_fill(1::$1, array[1000]); t float8 := 0; begin $2 for i in 1..1000 loop t := t + $3(a); end loop; assert t = 1000 * $4, t::text; end \$\$; select counts();"; }
q "expanded float8[], 1,000 calls: no copy while the flat form is kept" "the expanded array: detoast 0, unpack 0, flatten 0, alloc 0, copied 0" "$(loop float8 '' fsum 1000)"
q "expanded float8[] after an element was assigned: no copy either" "the expanded array: detoast 0, unpack 0, flatten 0, alloc 0, copied 0" "$(loop float8 'a[5] := 7;' fsum 1006)"
q "expanded int4[] after an assignment: flattened by every call" "the flattened copy: detoast 0, unpack 0, flatten 1000, alloc 0, copied 4024000" "$(loop int4 'a[5] := 7;' isum 1006)"

# x := grow(x, i). Before 18, PL/pgSQL passes a read-write array only to array_append and array_prepend.
got=$(sql -q -v so="$PWD/p.so" -c "do \$\$ declare a float8[] := '{}'; begin for i in 1..10000 loop a := grow(a, i); end loop; assert cardinality(a) = 10000 and fsum(a) = 50005000; end \$\$" -c 'select counts()' | sed -E 's/.*unpack ([0-9]+).*/\1/')
if [ "$PG_MAJOR" -ge 18 ]; then is "10,000 appends by an extension function: the array is copied at most once" yes "$([ "$got" -le 1 ] && echo yes || echo "$got copies")"
else is "10,000 appends by an extension function: copied by every call, before 18" 10000 "$got"; fi
no_crash
