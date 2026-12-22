# proves: CODEGEN-P3: another package can open the author's namespace; what it cannot do there; a missing impl is found on its line
# needs: blood
cp -R "$PROBES/codegen/common/." .; . ./lib.sh; project 18
main=schema/src/main.blood; cp $main plain
runs "a generated file opens geo and geo.inner and uses bare names" blood check schema

# with NAMESPACE TEXT   the slot program plus one more section
with() { { cat plain; echo "namespace $1"; echo "$2"; } > $main; }
line() { grep -n -- "$1" $main | head -1 | cut -d: -f1; }

with geo.inner 'pub fn pgood_more(p: Point) -> i32 { 0 }'
rejects "a child namespace does not see its parent's bare names" "unbound_name: Point" blood check schema
with geo.inner 'pub fn pgood_more(p: geo.Point) -> i32 { 0 }'
runs "control: the full name works there" blood check schema
with geo 'pub fn pgood_more() -> pgood.Error { bad_point("x") }'
rejects "a priv item stays hidden in its own namespace" "unbound_name: bad_point" blood check schema

with geo 'impl pgood.SqlType for Centroid { fn shape() -> pgood.SqlShape { pgood.SqlShape.owned("geo.Centroid", .Pod) } }'
rejects "an impl outside the type's and the trait's package is refused" orphan_impl blood check schema
cp plain $main; cp geo/src/geo__pgood.blood sidecar
echo 'impl pgood.SqlType for Centroid { fn shape() -> pgood.SqlShape { pgood.SqlShape.owned("geo.Centroid", .Pod) } }' >> geo/src/geo__pgood.blood
runs "control: the same impl inside the author's package is accepted" blood check schema
cp sidecar geo/src/geo__pgood.blood

with geo 'pub fn pgood_9(mut out: str) { pgood.slot<Centroid>(mut out, 9) }
pub fn pgood_10(mut out: str) { pgood.slot<pgood.Error>(mut out, 10) }'
blood check schema > missing.txt 2>&1
for t in Centroid pgood.Error; do
  has "missing impl for $t: the line of its slot" "rejected trait_impl: no impl of .pgood\.SqlType. for .*${t#pgood.}. .* at $main:$(line "slot<$t>"):[0-9]+" missing.txt
done
with geo 'pub fn pgood_9(mut out: str) {
    pgood.slot<Centroid>(mut out, 9)
    pgood.slot<pgood.Error>(mut out, 10)
}'
blood check schema --all-errors > first.txt 2>&1
is "control: two slots in one function report only the first" 1 "$(grep -c "rejected trait_impl" first.txt)"
echo 'pub fn pgood_unknown(mut out: str) { pgood.slot<Nowhere>(mut out, 11) }' >> $main
blood check schema --all-errors > stages.txt 2>&1
has "an unknown name is a [load] error" "\[load\] rejected unbound_name: Nowhere" stages.txt
lacks "and hides the [check] errors, even with --all-errors" "trait_impl" stages.txt

# The collector's cross-check: signatures as text, spelled as written.
cp plain $main; printf 'namespace geo\n/// Fails.\npub fn risky(p: view Point) -> f64 fails { pgood.Error } { fail bad_point("") }\n' > geo/src/risky.blood
blood map --sig --json geo > map.json
has "blood map prints parameters, modes and result as written" 'pub fn label\(p: Option<Point>, n: i32\) -> str"' map.json
has "and fails" 'pub fn risky\(p: view Point\) -> f64 fails \{ pgood\.Error \}' map.json
