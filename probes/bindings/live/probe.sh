# proves: bindings 4 to 8, 5.2, 5.3, 6.1 to 6.5, 7.1: one source over complete generated bindings runs on every major; unused shims are dropped
# needs: blood pg
# modes: dev release
. "$PROBES/bindings/common/common.sh"
generator "$WORK/bindgen"
bindings "$PG_BIN" "$PWD/pgsys"
rm pgsys/src/layout_tests.blood

build() { measure "$1" blood build ext --emit staticlib "--$MODE" -o ext.a; }
measure "blood check ext, cold" blood check ext
rm -rf .blood
build "blood build ext, cold"
echo '// edited' >> ext/src/ext.blood
build "blood build ext, after an edit"
note "store: $(du -sm .blood | cut -f1) MB"
measure "compile every shim at -O2" clang $FLAGS -g0 -O2 -fPIC -ffunction-sections -fvisibility=hidden -c -o shims.o pgsys/shims.c
note "shims: $(wc -c < pgsys/shims.c) bytes of C, $(wc -c < shims.o) of object"

# Not -fvisibility=hidden: 15's PG_MODULE_MAGIC does not mark its function as exported. The export list hides the rest.
shim ext.o ext.c
EXPORTS="Pg_magic_func columns nodes owner_after_error pg_finfo_columns pg_finfo_nodes pg_finfo_owner_after_error"
strip=; [ "$OS" = darwin ] && strip=-Wl,-dead_strip
link_so ext.so ext.o shims.o ext.a $strip
note "library: $(wc -c < ext.so) bytes"
nm ext.so | grep -oE '_?pgsys_[A-Za-z_]+$' | sed 's/^_//' | sort -u > kept
is "only the shims used are left, of $(grep -c '^int32 pgsys_' pgsys/shims.c)" "pgsys_InterruptPending pgsys_get_rel_name pgsys_nextval_internal pgsys_table_close pgsys_table_open" "$(paste -s -d ' ' kept)"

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

# A session that holds the sequence's lock, so that nextval waits and fails.
sql -c "create sequence s" -c "create function owner_after_error(oid, bool) returns int language c as '$PWD/ext.so'" > /dev/null
sql -c "begin; alter sequence s increment 1; select pg_sleep(60)" > /dev/null 2>&1 & blocker=$!
held="select count(*) from pg_locks where relation = 's'::regclass and granted and mode = 'ShareRowExclusiveLock'"
for i in $(seq 100); do [ "$(sql -c "$held")" = 1 ] && break; sleep 0.1; done
owner() { sql -c "set lock_timeout = 100" -c "select owner_after_error('s'::regclass, $1)" | tail -1; }
is "after a caught error the resource owner is the one from before" 1 "$(owner true)"
is "control: if the shim does not restore it, it is another" 2 "$(owner false)"
sql -c "select pg_terminate_backend(pid) from pg_locks where relation = 's'::regclass and granted" > /dev/null; wait $blocker
has "a shim that can end the transaction passes no owner" 'pgsys_SPI_commit\(void\) \{ PGOOD_TRY_XACT\(\)' pgsys/shims.c
no_crash

# A library named without its suffix: the server adds the one it was built with.
mkdir so dylib; cp ext.so so/ext.so; cp ext.so dylib/ext.dylib
load() { sql -c "LOAD '$PWD/$1/ext'" | grep -c ERROR; }
if [ "$OS" = darwin ] && [ "$PG_MAJOR" -ge 16 ]; then is "the suffix is .dylib" "1 0" "$(load so) $(load dylib)"
else is "the suffix is .so" "0 1" "$(load so) $(load dylib)"; fi
