# proves: A5, A6: a trap in a named callback is contained, one in a closure ends the process; deep recursion is a segmentation fault
# needs: blood
# modes: dev release
blood_lib . l.a
must ${CC:-clang} -w main.c l.a -o m
try() { local rc; ./m "$@" > out 2> err; rc=$?; echo "$(tr "\n" " " < out)exit $rc"; }
is "named @c_fn: the trap stops there and C sees its code" "returned -7 outer trap 0 exit 0" "$(try named 5)"
is "control: named @c_fn without a trap" "returned 1 outer trap 0 exit 0" "$(try named 1)"
is "closure: the trap ends the process with 101" "exit 101" "$(try closure 5)"
has "and it was the bounds check" 'index 5 out of bounds' err
is "control: the closure without a trap" "returned 1 outer trap 0 exit 0" "$(try closure 1)"
is "deep recursion dies of SIGSEGV, not a trap" "shallow 5050 exit 139" "$(try deep 0 2>/dev/null)"
