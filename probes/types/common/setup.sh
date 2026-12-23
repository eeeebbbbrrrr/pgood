# Sourced by the server probes in this area: builds the package in this directory with the common files.
cp "$PROBES"/types/common/*.blood src/; cp "$PROBES/types/common/shim.h" .
blood_lib . p.a; shim shim.o shim.c; link_so p.so shim.o p.a
pg_up
q() { local s; printf '%s\n' "$3" > q.sql; s=$(sql -q -v so="$PWD/p.so" -f q.sql | plain | sed -E 's|shim\.h:[0-9]+|shim.h:N|'); is "$1" "$2" "$s"; }   # q LABEL WANT SQL
define() { sql -q -v ON_ERROR_STOP=1 -v so="$PWD/p.so" -f - > def.out || { bad "setup: SQL" "$(cat def.out)"; exit 1; }; }
