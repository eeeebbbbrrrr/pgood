# proves: bindings 7.3, B8: the generator wraps thirteen macros from their types; clang finds the result type itself
# needs: blood pg
. "$PROBES/bindings/common/common.sh"
generator "$WORK/bindgen"
bindings "$PG_BIN" "$PWD/pgsys"
is "each has one wrapper" 13 "$(for m in $(sed -E 's/\(.*//; s/.*[ *]//' rules); do grep -cE "[ *]pgsys_$m\\(" pgsys/shims.c; done | grep -c '^1$')"
runs "and C accepts them" clang $FLAGS -O2 -c -o shims.o pgsys/shims.c

# try RULES CALL   the type of each macro, as clang finds it. `(0, M)` turns a bitfield or an lvalue into a plain value.
try() { { echo '#include "all.h"'; awk -v call="$2" '/^macro void [A-Z]/ { next } {
    sub(/^macro /, ""); open = index($0, "("); head = open ? substr($0, 1, open - 1) : $0; match(head, /[A-Za-z_0-9]+$/); name = substr(head, RSTART); type = substr(head, 1, RSTART - 1)
    params = args = ""; if (open) { params = substr($0, open + 1, length($0) - open - 1); n = split(params, p, ","); for (i = 1; i <= n; i++) { match(p[i], /[A-Za-z_0-9]+$/); args = args (i > 1 ? ", " : "") substr(p[i], RSTART) }; args = "(" args ")" }
    printf "void t%d(%s) { __auto_type v = %s; %s r = v; (void) r; }\n", NR, (params ? params : "void"), (call == "" ? "(0, " name args ")" : call), type }' "$1"; } > "$1.c"; }
try rules; runs "clang finds every result type, and it converts to the one in the rule" clang $FLAGS -fsyntax-only -Ipgsys rules.c
echo 'macro unsigned lp_off(ItemId a)' > bit; try bit 'a->lp_off'; rejects "control: without the comma a bitfield is refused" "bit-field" clang $FLAGS -fsyntax-only -Ipgsys bit.c
echo 'macro unsigned ItemIdGetOffset(int a)' > wrong; try wrong; rejects "a wrong parameter type is refused" "is not a pointer" clang $FLAGS -fsyntax-only -Ipgsys wrong.c
echo 'macro TupleDesc ItemIdGetOffset(ItemId a)' > result; try result; rejects "and so is a wrong result type" "integer to pointer conversion" clang $FLAGS -fsyntax-only -Ipgsys result.c
