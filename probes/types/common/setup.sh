# Sourced by the server probes in this area: builds the package in this directory with the common files.
T=$PROBES/types/common; LIB="$T/pg.blood $T/low.blood $T/flat.blood"; EXTRA_C="seen.c $(ls test.c 2>/dev/null)"
cp "$T/seen.c" "$T/headers" .; cat "$T/rules" $(ls rules 2>/dev/null) > r && mv r rules
. "$PROBES/runtime/common/build.sh"
q() { local s; printf '%s\n' "$3" > q.sql; s=$(sql -q -v so="$PWD/rt.so" -f q.sql | plain); is "$1" "$2" "$s"; }   # q LABEL WANT SQL
