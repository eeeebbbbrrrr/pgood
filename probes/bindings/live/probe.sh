# proves: bindings 4 to 8, 5.2, 5.3, 6.1 to 6.5, 7.1: one source over complete generated bindings runs on every major; unused shims are dropped
# needs: blood pg
# modes: dev release
. "$PROBES/bindings/common/common.sh"
generator "$WORK/bindgen"
bindings "$PG_BIN" "$PWD/pgsys"
rm pgsys/src/layout_tests.blood

build() { measure "$1" blood build ext --emit staticlib --host-trap "--$MODE" -o ext.a; }
measure "blood check ext, cold" blood check ext
rm -rf .blood
build "blood build ext, cold"
echo '// edited' >> ext/src/ext.blood
build "blood build ext, after an edit"
note "store: $(du -sm .blood | cut -f1) MB"
measure "compile every shim at -O2" clang $FLAGS -g0 -O2 -fPIC -ffunction-sections -fvisibility=hidden -c -o shims.o pgsys/shims.c
note "shims: $(wc -c < pgsys/shims.c) bytes of C, $(wc -c < shims.o) of object"

awk -f "$PROBES/bindings/common/entries.awk" ext/src/ext.blood > entries.c
shim entries.o entries.c -Ipgsys; shim pgood.o pgsys/pgood.c
# Not -fvisibility=hidden: 15's PG_MODULE_MAGIC does not mark its function as exported. The export list hides the rest.
EXPORTS="Pg_magic_func columns nodes pg_finfo_columns pg_finfo_nodes"
strip=; [ "$OS" = darwin ] && strip=-Wl,-dead_strip
link_so ext.so entries.o pgood.o shims.o ext.a $strip
note "library: $(wc -c < ext.so) bytes"
nm ext.so | grep -oE '_?pgsys_[A-Za-z_]+$' | sed 's/^_//' | sort -u > kept
is "only the shims used are left, of $(grep -c '^ErrorData \*pgsys_' pgsys/shims.c)" "$(echo pgsys_{InterruptPending,ItemIdGetLength,ItemIdGetOffset,ItemIdIsNormal,ItemIdSetNormal,MemoryContextAlloc,MemoryContextDelete,get_rel_name,makeVar,table_close,table_open})" "$(paste -s -d ' ' kept)"

is "the manifest accepts a list of every global" 1 "$(( $(grep -o '"[A-Za-z_][A-Za-z_0-9]*"' pgsys/package.blood | sort -u | wc -l) > 500 ))"

# In a release build a copy of the record costs nothing: only the field is loaded.
body() { objdump -dr ext.a 2>/dev/null | awk -v f="$1" '/^[0-9a-f]+ <.*>:$/ { on = ($2 == "<" f ">:" || $2 == "<_" f ">:"); next } on'; }
if [ "$MODE" = release ]; then
  body ext_refcnt > refcnt; body ext_work_mem > work_mem
  at=$(printf '0x%x' "$(awk -F'\t' '$2 == "RelationData.rd_refcnt" { print $3 }' pgsys/index.txt)")
  case $(uname -m) in
    arm64|aarch64) load="ldr[[:space:]]+w[0-9]+, \\[x[0-9]+, #$at\\]"; value='ldr[[:space:]]+w[0-9]+, \[x[0-9]+\]' ;;
    *) load="mov[a-z]*[[:space:]]+$at\\(%r([^sb][a-z0-9]*|bx|si)\\), *%"; value='mov[a-z]*[[:space:]]+\(%r[a-z0-9]+\), *%' ;;
  esac
  is "rel.read().rd_refcnt is one 4-byte load at $at" 1 "$(grep -cE "$load" refcnt)"
  has "control: the disassembly names what it calls" 'RELOC|R_(X86_64|AARCH64)_' refcnt
  lacks "and the record is not copied" 'mem(cpy|move)' refcnt
  # A relocation is printed after its instruction, so the line after the last one is what uses the address.
  awk '/work_mem *$/ { getline; last = $0 } /work_mem@|work_mem-/ { getline; last = $0 } END { print last }' work_mem > use
  has "a global is its address, then one load" "$value" use
fi

pg_up
sql -v so="$PWD/ext.so" -f live.sql | plain > got
same "a call, fields, a null, a global, an error, nodes and bitfields" expected got

no_crash

# A library named without its suffix: the server adds the one it was built with.
mkdir so dylib; cp ext.so so/ext.so; cp ext.so dylib/ext.dylib
load() { sql -c "LOAD '$PWD/$1/ext'" | grep -c ERROR; }
if [ "$OS" = darwin ] && [ "$PG_MAJOR" -ge 16 ]; then is "the suffix is .dylib" "1 0" "$(load so) $(load dylib)"
else is "the suffix is .so" "0 1" "$(load so) $(load dylib)"; fi
