# proves: A8, A16: the example of 00 section 1 compiles for two majors after projection, and its settings can be served by glue or by a test
# needs: blood
# modes: dev release
cp "$PROBES/codegen/common/project.awk" .
spec=$PROBES/../docs/plan/00-architecture.md
if [ -f "$spec" ]; then
  awk '/^### 1.2 Source/ {s = 1} s && /^```blood/ {p = 1; next} p && /^```/ {exit} p' "$spec" > spec.blood
  same "the example here is the one in the document" spec.blood example.blood
else note "the document is not here, so the example was not compared with it"; fi
mkdir -p geo/src; out=geo/src/geo.blood
cp example.blood $out; rejects "control: Blood refuses the unprojected file" "@pg." blood check .

for v in 16 17; do
  awk -v major=$v -f project.awk example.blood > $out
  runs "A8: $v: compiles" blood check .
  is "A8: $v: same lines, same lengths" "$(awk '{print length($0)}' example.blood)" "$(awk '{print length($0)}' $out)"
  is "A8: $v: its own branch" "$([ $v = 16 ] && echo settings || echo serialize)" "$(sed -nE 's/^priv fn explain_option.*"([a-z]+)".*/\1/p' $out)"
  (cd geo && blood test . > ../t.out 2>&1); has "A8: $v: its test block passes" "passed=1 failed=0" t.out
  sed 's/dy \* dy/dy * nope/' $out > n; mv n $out
  want=$(awk '/dy \* dy/ {print NR ":" index($0, "dy * dy") + 5}' example.blood)
  blood check . > e.out 2>&1; has "A8: $v: a mistake is reported at the author's line and column ($want)" "unbound_name.*geo.blood:$want" e.out
done

awk -v major=17 -f project.awk example.blood > $out
blood_lib glue g.a; must ${CC:-clang} -w main.c g.a -o m
is "A16: glue serves the author's Settings from C" "limit 1000: 961 rows/limit 960: -1 rows/places 7" "$(./m | paste -s -d / -)"
(cd glue && blood test . > ../t.out 2>&1); has "A16: a test in another package replaces the layer" "passed=1 failed=0" t.out
cat author_test.blood >> $out
(cd geo && blood test . > ../t.out 2>&1); has "A16: so does a test in the author's package" "passed=2 failed=0" t.out
sed 's/max_rows() -> i32 { 4 }/max_rows() -> i32 { 9 }/' $out > n; mv n $out
(cd geo && blood test . > ../t.out 2>&1); has "  control: with another value the same test fails" "failed=1" t.out
