# proves: bindings 6.1, 8, BINDINGS-P8: Blood gives every record C's size and alignment; the whole of pgsys passes the checker
# needs: blood pg
. "$PROBES/bindings/common/common.sh"
generator "$WORK/bindgen"
(cd "$WORK/gen" && runs "the C type parser's own tests" blood test)
bindings "$PG_BIN" "$PWD/pgsys"
count() { awk -F'\t' -v k="$1" '$1 == k { print $2 }' "$WORK/src/pgsys/counts.txt"; }

note "not compared, because C has no name for them: $(sed -n 's/: not compared.*//p' pgsys/report.txt | paste -s -d ' ' -)"
cd pgsys
is "no record is left as bytes" 0 "$(count 'records unmapped')"
runs "size and alignment of $(count 'records checked against C') records" blood test
measure "blood check of all of pgsys, cold" blood check
note "store: $(du -sm .blood | cut -f1) MB"

# Control: one record a byte longer than C's is noticed.
sed -i.bak -E 's/(pub struct ItemPointerData \{ )/\1pub extra: u8, /' src/types.blood
rejects "control: a wrong layout fails" ItemPointerData blood test -k layout
mv src/types.blood.bak src/types.blood

# Why the tests are split: one function with this many checks.
{ echo 'namespace pgsys'; echo 'test "all at once" {'; echo '    let bad: u64 = 0'; grep -h '^    if std.mem.size_of' src/layout_tests.blood; echo '    assert bad == 0'; echo '}'; } > one
mv one src/layout_tests.blood
if o=$(blood test 2>&1); then note "one test with $(count 'records checked against C') checks: accepted"; else note "one test with $(count 'records checked against C') checks: $(echo "$o" | grep -iE 'overflow|signal|crash|error' | head -1 | cut -c1-120)"; fi
