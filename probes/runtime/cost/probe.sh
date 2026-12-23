# proves: RUNTIME-P9 (costs): what an entry point, a bounds check, a wrapper, a release and an interrupt check cost
# needs: blood pg
EXTRA_C=test.c; . "$PROBES/runtime/common/build.sh"
is "the timed functions work" "1 1 2 7 7 7 7" "$(echo $(q 'select bare(1)' 'select noop(1)' 'select armed(1)' 'select guarded(7)' 'select release(7)' 'select nothrow(7)' 'select checks(7)'))"
N=20000000; for f in bare noop armed calls; do CALLS="${CALLS:-} ns(\$\$select drive('$f(int)', $N)\$\$, $N),"; done
set -- $(q "set jit = off" "select concat_ws(' ', $CALLS ns('select guarded(20000000)', 20000000), ns('select release(20000000)', 20000000), ns('select nothrow(20000000)', 20000000), ns('select checks(20000000)', 20000000))")
is "eight timings" 8 $#
sub() { awk "BEGIN {printf \"%.1f\", $1 - $2}"; }
note "ns, best of five, asserts=$ASSERTS: entry point $(sub $2 $1), of a body with a bounds check $(sub $3 $1), that may call Postgres $(sub $4 $1), guarded call $5, release $6, nothrow call $7, interrupt check $8"
no_crash
