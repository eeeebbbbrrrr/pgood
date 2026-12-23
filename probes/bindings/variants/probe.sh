# proves: bindings 1.2, P6: the same headers give other layouts and other functions when a build option changes
# needs: blood pg
. "$PROBES/bindings/common/common.sh"
generator "$WORK/bindgen"
bindings "$PG_BIN" "$PWD/built"
SERVER_INC=$INC SERVER_FLAGS=$FLAGS

changes() { diff <(grep -E "^(rec|field)	" built/index.txt | sort) <(grep -E "^(rec|field)	" "$1/index.txt" | sort) | sed -nE 's/^[<>] (rec|field)	([A-Za-z0-9_]+).*/\2/p' | sort -u | paste -s -d ' ' -; }
size() { awk -F'\t' -v r="$2" '$1 == "rec" && $2 == r { sub("/.*", "", $3); print $3 }' "$1/index.txt"; }

variant same -UNUSED_OPTION
is "control: the same options give the same layouts" "" "$(changes same)"

if grep -q '^#define USE_ASSERT_CHECKING 1' "$INC/pg_config.h"; then with=built without=other; variant other -USE_ASSERT_CHECKING
else with=other without=built; variant other USE_ASSERT_CHECKING; fi
note "assertions change: $(changes other), of $(grep -c '^rec' built/index.txt) records"
changes other | tr ' ' '\n' > changed
has "MemoryContextMethods depends on assertions" '^MemoryContextMethods$' changed
for r in JumbleState MemoryContextMethods MemoryChunk; do note "$r: $(size $with $r) bytes with assertions, $(size $without $r) without"; done
names() { awk -F'\t' '$1 == "fn" { print $2 }' "$1/index.txt" | sort; }
comm -3 <(names $with) <(names $without) | tr -d '\t' > functions
note "functions declared only with or only without them: $(paste -s -d ' ' functions)"
has "AssertTransactionIdInAllowableRange is one" '^AssertTransactionIdInAllowableRange$' functions

if grep -q '^#define USE_ICU 1' "$INC/pg_config.h"; then variant icu -USE_ICU; else variant icu USE_ICU; fi
# The change is in a record nested in this one, so compare every declaration.
declared() { grep -E '^@.*pub struct ' "$1/src/types.blood" | sort; }
diff <(declared built) <(declared icu) | grep -oE 'pub struct [A-Za-z0-9_]+' | sort -u > changed
note "ICU changes: $(sed 's/pub struct //' changed | paste -s -d ' ' -)"
has "a member of pg_locale_struct depends on ICU" 'pg_locale_struct' changed
