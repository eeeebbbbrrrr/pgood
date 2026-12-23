# proves: bindings 1, 2, 3.5, 6.5: a Blood program runs clang, reads its JSON and finds the counts in the plan; clang sorts the macros
# needs: blood pg
. "$PROBES/bindings/common/common.sh"
generator "$WORK/bindgen"
(cd "$WORK/gen" && runs "the reader's own tests" blood test)
use_server "$PG_BIN"
settle "$PWD"

note "its output: $(clang $FLAGS -fsyntax-only -Xclang -ast-dump=json all.h | wc -c | awk '{ printf "%d", $1 / 1000000 }') MB"
start=$(now); sort_macros "$PWD/all.h" macros
note "sort the macros: $(awk -v a="$start" -v b="$(now)" 'BEGIN { printf "%.1f", b - a }') s"
bindings "$PG_BIN" "$PWD/pgsys"
sed 's/^time /note bindgen: /' pgsys/log
measure "bindgen, all steps" "$WORK/bindgen" "$PWD/pgsys" "$INC" "$PWD/pgsys/all.h" "$PWD/pgsys/exports" "$PWD/pgsys/macros/integers" $FLAGS

cp -R pgsys again && rm -rf again/src/* && cp "$PROBES"/../runtime/pgood/*.blood again/src && rm again/src/value.blood
must "$WORK/bindgen" "$PWD/again" "$INC" "$PWD/pgsys/all.h" "$PWD/pgsys/exports" "$PWD/pgsys/macros/integers" $FLAGS
for f in src shims.c package.blood index.txt; do cmp -s <(cat pgsys/$f pgsys/$f/* 2>/dev/null) <(cat again/$f again/$f/* 2>/dev/null) || echo "$f"; done > differ
is "two generations are byte-identical" "" "$(cat differ)"

n() { wc -l < "macros/$1" | tr -d ' '; }
{ cat pgsys/counts.txt
  printf 'headers\t%s\n' "$(bound | wc -l | tr -d ' ')"
  printf 'macros, object-like and not empty\t%s\n' "$(n objects)"
  printf 'macros, integer constants\t%s\n' "$(n integers)"
  printf 'of these, OIDs named F_*\t%s\n' "$(grep -c '^F_' macros/integers)"
  printf 'macros, string literals\t%s\n' "$(n strings)"
  printf 'macros, float or address constants\t%s\n' "$(n constants)"
  printf 'macros, code at run time\t%s\n' "$(n runtime)"
  printf 'macros, not expressions\t%s\n' "$(n statements)"
  printf 'macros, function-like\t%s\n' "$(n functions)"; } > counts

has "ProcArrayLock needs code at run time" '^ProcArrayLock$' macros/runtime
has "InvalidSnapshot is an address constant" '^InvalidSnapshot$' macros/constants
has "PG_VERSION is a string" '^PG_VERSION$' macros/strings
has "BLCKSZ is an integer" '^BLCKSZ$' macros/integers
clang_accepts "$PWD/all.h" "$INTEGER" < macros/strings > asked
is "the integer question turns every string away" 0 "$(wc -l < asked | tr -d ' ')"
clang_accepts "$PWD/all.h" 'enum { e_# = 0*!!(@) };' < macros/strings > folded
same "control: without _Generic it accepts every string" macros/strings folded
is "a macro is one thing only" "$(n objects)" "$(cat macros/{strings,integers,constants,runtime,statements} | sort -u | wc -l | tr -d ' ')"

# The plan's table was made on macOS arm64 with assertions on. Other builds declare a little more or less.
want=expected/$("$PG_BIN/pg_config" --version | awk '{ print $2 }')
if reference_build && [ -f "$want" ]; then same "the counts are those in the plan" "$want" counts
else is "it finds functions, records and enums" 1 "$(awk -F'\t' '($1 == "functions" && $2 > 9000) || ($1 == "structs" && $2 > 1200) || ($1 == "enums" && $2 > 200) { n++ } END { print (n == 3) }' counts)"; note "counts: $(tr '\t' ' ' < counts | paste -s -d ';' -)"; fi

(cd capture && must blood build -o "$WORK/cap")
is "std.sys.Process.run captures 128 MiB" 134217728 "$("$WORK/cap" 134217728 2>&1)"
is "control: and refuses one byte more" refused "$("$WORK/cap" 134217729 2>&1)"
