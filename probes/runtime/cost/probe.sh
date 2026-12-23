# proves: RUNTIME-P9 (costs): what a wrapper, a trap boundary, a guard and an interrupt check cost
# needs: blood pg
. "$PROBES/runtime/common/build.sh"
is "the timed functions work" "1 1 2 7 7 7" "$(echo $(q 'select bare(1)' 'select noop(1)' 'select armed(1)' 'select guarded(7)' 'select nothrow(7)' 'select checks(7)'))"
N=20000000; for f in bare noop armed; do CALLS="${CALLS:-} ns(\$\$select drive('$f(int)', $N)\$\$, $N),"; done
set -- $(q "set jit = off" "select concat_ws(' ', $CALLS ns('select guarded(20000000)', 20000000), ns('select nothrow(20000000)', 20000000), ns('select checks(20000000)', 20000000))")
is "six timings" 6 $#
sub() { awk "BEGIN {printf \"%.1f\", $1 - $2}"; }
note "ns, best of five, asserts=$ASSERTS: wrapper $(sub $2 $1), with an armed trap boundary $(sub $3 $1), guarded call $4, nothrow call $5, interrupt check $6"
no_crash
