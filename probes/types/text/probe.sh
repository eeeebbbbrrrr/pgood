# proves: TYPES-P1: text, handles, NULLs and fixed structs reach Blood as views of Postgres's own bytes; every copy is counted
# needs: blood pg
# modes: dev release
. "$PROBES/types/common/setup.sh"
define <<'S'
create function add_opt(int, int) returns int as :'so' language c;
create function label(text) returns text as :'so' language c strict;
create function dist1(point) returns float8 as :'so' language c strict;
create function str_len(text) returns int as :'so' language c strict;
create function owned_len(text) returns int as :'so' language c strict;
create function text_len(text) returns int as :'so' language c strict;
create function text_len_twice(text) returns int as :'so' language c strict;
create function same(text) returns text as :'so' language c strict;
create function pick(text, text, bool) returns text as :'so' language c strict;
create function counts() returns text as :'so' language c;
create function form(text) returns text as :'so' language c strict;
create table s(k int, pad bool default true, v text, e text);   -- pad puts short values on odd addresses
alter table s alter e set storage external;
insert into s(k, v) values (1, ''), (2, 'x'), (3, repeat('é', 60)), (4, repeat('abc', 400)), (5, repeat('q', 10000)), (6, repeat('0123456789', 300000));
insert into s(k, e) values (7, repeat('0123456789', 64000));
create view t as select k, coalesce(v, e) v from s;
create table pts(pad bool, p point); insert into pts values (true, '(1.5,2)');
S

# form, length seen by Blood, does it match, where the view points and what it took
q "str: a view of the argument unless it is toasted, then one detoast" "\
1|short|0|t|the argument: detoast 0, unpack 0, flatten 0, alloc 0, copied 0
2|short|1|t|the argument: detoast 0, unpack 0, flatten 0, alloc 0, copied 0
3|short|120|t|the argument: detoast 0, unpack 0, flatten 0, alloc 0, copied 0
4|plain|1200|t|the argument: detoast 0, unpack 0, flatten 0, alloc 0, copied 0
5|compressed|10000|t|the detoasted copy: detoast 1, unpack 0, flatten 0, alloc 0, copied 0
6|external|3000000|t|the detoasted copy: detoast 1, unpack 0, flatten 0, alloc 0, copied 0
7|external|640000|t|the detoasted copy: detoast 1, unpack 0, flatten 0, alloc 0, copied 0" \
  "select k, form(v), l, l = octet_length(v), c from (select k, v, str_len(v) l, counts() c from t offset 0) x;"
q "Text.as_str: the same" "\
2|1|the argument: detoast 0, unpack 0, flatten 0, alloc 0, copied 0
4|1200|the argument: detoast 0, unpack 0, flatten 0, alloc 0, copied 0
7|640000|the detoasted copy: detoast 1, unpack 0, flatten 0, alloc 0, copied 0" \
  "select k, text_len(v), counts() from t where k in (2, 4, 7);"
q "as_str twice on a toasted value detoasts twice" "1280000|the detoasted copy: detoast 2, unpack 0, flatten 0, alloc 0, copied 0" \
  "select text_len_twice(v), counts() from t where k = 7;"
q "control: an owned copy is recognized as one" "1200|elsewhere: detoast 0, unpack 0, flatten 0, alloc 0, copied 0" \
  "select owned_len(v), counts() from t where k = 4;"

q "a handle comes back as it was, still toasted, with nothing read" "\
2|short|t|-: detoast 0, unpack 0, flatten 0, alloc 0, copied 0
5|compressed|t|-: detoast 0, unpack 0, flatten 0, alloc 0, copied 0
7|external|t|-: detoast 0, unpack 0, flatten 0, alloc 0, copied 0" \
  "select k, form(same(v)), same(v) = v, counts() from t where k in (2, 5, 7);"
q "one of two handles" "b|a|-: detoast 0, unpack 0, flatten 0, alloc 0, copied 0" "select pick('a', 'b', true), pick('a', 'b', false), counts();"
q "a returned str costs one allocation and one copy" "place: Ann|-: detoast 0, unpack 0, flatten 0, alloc 1, copied 10" "select label('Ann'), counts();"
q "view Point: in place" "3.5|the argument: detoast 0, unpack 0, flatten 0, alloc 0, copied 0" "select dist1(p), counts() from pts;"

q "Option is NULL, both ways" "3|101|" "select add_opt(1, 2), add_opt(1, null), add_opt(0, 1);"
q "NULL for a plain parameter is an error" "ERROR:  22004: argument 1 must not be null
LOCATION:  leave, shim.h:N" "\\set VERBOSITY verbose
select add_opt(null, 1);"
no_crash
