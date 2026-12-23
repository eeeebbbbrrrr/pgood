# proves: bindings 7.2, B9: a call graph of the server shows which functions cannot throw, and that few can be proved
# needs: blood pg
. "$PROBES/bindings/common/common.sh"
if [ "$OS" = darwin ]; then dis() { otool -tVX "$1"; }; mac=1
else dis() { objdump -d --no-show-raw-insn "$1"; }; mac=0; nm "$PG_BIN/postgres" 2>/dev/null | grep -q ' t ' || note "the server is stripped, so fewer functions can be proved"; fi
generator "$WORK/bindgen"
bindings "$PG_BIN" "$PWD/pgsys"

dis "$PG_BIN/postgres" | awk -v mac=$mac -f graph.awk > graph
awk -f reach.awk graph | sort -u > direct
awk -v indirect=1 -f reach.awk graph | sort -u > any
awk '$1 == "function" { print $2 }' graph | sort -u > present
awk -F'\t' '$1 == "fn" && $4 == "extern" { print $2 }' pgsys/index.txt | sort -u | comm -12 - present > api
comm -23 api any > proved
comm -23 api direct | comm -12 - any > unsure
note "extern functions examined $(wc -l < api), provably cannot throw $(wc -l < proved), no direct throw but an indirect call $(wc -l < unsure)"

# A callee that the graph does not know would make its callers look safe.
if [ "$OS" = darwin ]; then nm -u "$PG_BIN/postgres" | sed 's/^ *_//'; else nm -D --undefined-only "$PG_BIN/postgres" | awk '{ sub(/@.*/, "", $NF); print $NF }'; fi | sort -u > imported
awk '$1 == "call" { print $3 }' graph | sort -u | comm -23 - present | comm -23 - imported > unknown
is "every callee is in the disassembly or imported" "" "$(head -20 unknown)"
has "control: palloc can throw" '^palloc$' any
has "control: pg_re_throw can throw" '^pg_re_throw$' direct
is "control: the disassembly names the call that throws" 1 "$(grep -cE '^call pg_re_throw (siglongjmp|__longjmp_chk|longjmp)$' graph | awk '{ print ($1 > 0) }')"
has "control: something is provable" '^list_member_ptr$|^GetCurrentTransactionNestLevel$|^IsTransactionState$' proved
is "at most one in five is provable" 1 "$(( $(wc -l < proved) * 5 < $(wc -l < api) ))"
for f in bms_is_member pg_mblen RelationClose; do
  if grep -qx "$f" api; then lacks "$f cannot be proved" "^$f\$" proved; else note "$f is not an extern function here"; fi
done
# The proof is about one build: all that this function calls is in an Assert.
if assertions; then lacks "BufferGetBlockNumber cannot be proved, with assertions" '^BufferGetBlockNumber$' proved
else has "BufferGetBlockNumber is proved, without assertions" '^BufferGetBlockNumber$' proved; fi
