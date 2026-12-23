# proves: TYPES-P1: text, handles, NULLs and fixed structs reach Blood as views of Postgres's own bytes; every copy is counted
# needs: blood pg
# modes: dev release
. "$PROBES/types/common/setup.sh"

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
q "NULL for a plain parameter is an error" "ERROR:  22004: argument 1 must not be null" "\\set VERBOSITY verbose
select add_opt(null, 1);"
no_crash
