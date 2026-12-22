# proves: CODEGEN-P4, P5, P6, P10: a pure trait describes SQL types; a host program evaluates it without the extension or Postgres; layouts match C
# needs: blood
cp -R "$PROBES/codegen/common/." .; . ./lib.sh; project 18
TIMEFORMAT=%R
cold=$( { time blood build schema -o slots >build.log 2>&1; } 2>&1 ); warm=$( { time blood build schema -o slots >/dev/null 2>&1; } 2>&1 )
[ -x slots ] || bad "the slot program builds" "$(cat build.log)"
note "slot program build: $cold s with an empty store, $warm s unchanged"
./slots > got
same "shape, size and alignment of every slot, through Option and Vec" slots.jsonl got
if [ "$OS" = darwin ]; then nm -u slots; else nm -D --undefined-only slots; fi > undefined.txt
{ cat undefined.txt; nm slots; } > all.txt 2>/dev/null
lacks "nothing from Postgres is linked or wanted" "pgsys_|palloc|errstart" all.txt
has "control: the program has symbols to look at" "malloc|mmap|write" undefined.txt
blood_lib glue geo.a
nm geo.a > glue.txt 2>/dev/null
has "control: the glue root of the same workspace does want them" "pgsys_text_new" glue.txt

runs "sql_cmp orders NaN last" blood test pgood
sed -i.bak 's/sql_cmp(nan, nan) == 0/sql_cmp(nan, nan) == 1/' pgood/src/sql_cmp_tests.blood
if blood test pgood >t.log 2>&1; then bad "control: a wrong expectation fails"; else ok "control: a wrong expectation fails"; fi

echo 'pub trait Reads { fn load(d: u64) -> i32 needs { std.Unsafe } }' >> pgood/src/shape.blood
rejects "a trait method cannot declare needs" "old_syntax" blood check pgood

mkdir -p l/src; echo 'Package { name: "layout", src: "src", entry: "layout.main", caps: [.Stdio] }' > l/package.blood; mv layout.blood l/src
(cd l && blood build . -o layout) > l.log 2>&1 || bad "layout program" "$(cat l.log)"
must ${CC:-clang} -o clayout layout.c
l/layout > blood.txt; ./clayout > c.txt
same "C and Blood agree on size and alignment" c.txt blood.txt
same "and on the values every platform must give" layout.expected blood.txt
