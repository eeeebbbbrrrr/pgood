# proves: bindings 7.3, B8: thirteen macros compile as shims from one source; clang finds the result type
# needs: pg
. "$PROBES/bindings/common/common.sh"
use_server "$PG_BIN"
runs "thirteen shims" clang $FLAGS -O2 -c -o m.o m.c
rejects "control: without the comma a bitfield is refused" "bit-field" clang $FLAGS -fsyntax-only -DCONTROL m.c
rejects "a wrong parameter type is refused" "is not a pointer" clang $FLAGS -fsyntax-only -DWRONG m.c
