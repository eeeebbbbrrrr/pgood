# Reads the graph. Prints every function that reaches a seed. With indirect=1 an indirect call counts as one.
BEGIN {
    n = split("errstart errstart_cold errfinish pg_re_throw ReThrowError siglongjmp __longjmp_chk ____longjmp_chk longjmp errsave_start errsave_finish ThrowErrorData ProcessInterrupts check_stack_depth", s, " ")
    for (i = 1; i <= n; i++) push(s[i])
}
function push(f) { if (!(f in seen)) { seen[f]; queue[++tail] = f } }
$1 == "indirect" && indirect { push($2) }
$1 == "call" && !(($2, $3) in edge) { edge[$2, $3]; callers[$3] = callers[$3] " " $2 }
END {
    for (head = 1; head <= tail; head++) { n = split(callers[queue[head]], c, " "); for (i = 1; i <= n; i++) push(c[i]) }
    for (f in seen) print f
}
