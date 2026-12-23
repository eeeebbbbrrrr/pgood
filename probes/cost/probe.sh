# proves: RUNTIME-P9 (call cost): what an SQL call of a Blood function costs beside the same C function, itemized
# needs: blood pg
export BLOOD_CPU=generic    # what a package ships, and what Postgres itself is built for
EXTRA_C=cost.c; . "$PROBES/runtime/common/build.sh"
W="'a banana and a cabana'::text"
is "C and Blood give the same answers" "4 4 5 5 9 9 4 4 3 3 5 5" "$(echo $(q "select concat_ws(' ', c_id(4,0), b_id(4,0), c_add(2,3), b_add(2,3), c_text($W,0), b_text($W,0), c_typlen(23,0), b_typlen(23,0), c_calls(3,0), b_calls(3,0), c_owned(4,0), b_owned(4,0))"))"
is "an error in the guarded call comes out whole, and the interrupts are released" "ERROR: XX000: overflow LOCATION: one, cost.c:N 0" "$(echo $(q 'select b_owned(2147483647,1)' "select substring(frame_state() from 'holdoff=(\d)')"))"
is "both check for overflow, C with an error and Blood with a trap" "2" "$(q 'select c_add(2147483647,1)' 'select b_add(2147483647,1)' | grep -c ^ERROR)"

# Every function once per round, each time in a new session, so that drift hits all of them alike.
one() { echo "\\c
set jit = off; insert into r select '$1', 'call', bench('$1($2,int)', $3, 3, $4);"; [ -n "${5:-}" ] && echo "insert into r select '$1', 'query', query(\$\$select count($1($3, i)) from generate_series(1, 1000000) i\$\$);"; }
for i in $(seq "${ROUNDS:-9}"); do for l in c_ b_; do
  for f in id add owned; do one $l$f int 2 300000 x; done; one ${l}text text "$W" 300000 x; one ${l}typlen oid 23::oid 300000 x
  for k in 0 10 100; do one ${l}calls int $k $((300000 / (k / 10 + 1))) | sed "s/select '${l}calls'/select '${l}calls$k'/"; done; done; done > bench.sql
must sql -q -v ON_ERROR_STOP=1 -f bench.sql
t() { sql -c "select round(percentile_cont(.5) within group (order by ns)::numeric, 1) from r where f = '$1' and how = '${2:-call}'"; }
per() { awk "BEGIN {printf \"%.1f\", ($(t "$1calls100") - $(t "$1calls10")) / 90}"; }
note "ns per call, median of ${ROUNDS:-9} sessions, asserts=$ASSERTS; in brackets ns per row of a whole query"
for f in id add text typlen owned; do note "$f: C $(t c_$f) ($(t c_$f query)), Blood $(t b_$f) ($(t b_$f query))"; done
note "entry that may call Postgres and does not: C $(t c_calls0), Blood $(t b_calls0); one more guarded call: C with PG_TRY $(per c_), Blood $(per b_)"
# Wide bounds: these only catch a cost of another order, such as a frame that is no longer cheap.
under() { local a; a=$(t "$2"); awk "BEGIN {exit !($a > 0 && $a < $3)}" && ok "$1" || bad "$1" "$a ns, bound $3"; }
under "a Blood entry costs less than 1 us" b_id 1000
under "a body with an owned value, a defer and a guarded call costs less than 2 us" b_owned 2000
no_crash
