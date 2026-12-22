# proves: CODEGEN-P2: blanking annotations and gated units in place compiles for each major and moves no line or column
# needs: blood
cp "$PROBES/codegen/common/project.awk" .; mkdir src
widths() { awk '{print length($0)}' "$1"; }

cp author/m.blood src/m.blood
rejects "control: the author's file itself is refused" "@pg." blood check .

for v in 16 17; do
  awk -v major=$v -f project.awk author/m.blood > src/m.blood
  runs "$v: compiles" blood check .
  is "$v: every line keeps its length" "$(widths author/m.blood)" "$(widths src/m.blood)"
  lacks "$v: no annotation is left" "@pg" src/m.blood
  # Lines that differ may only have lost text, or had a doc turned into a comment.
  is "$v: what remains is where it was" 0 "$(paste -d '\001' author/m.blood src/m.blood | awk -F '\001' '{for (i=1; i<=length($2); i++) {c=substr($2,i,1); if (c!=" " && c!="/" && c!=substr($1,i,1)) n++}} END {print n+0}')"
done
is "each major got its own function" "r.a + r.old/r.a" "$(for v in 16 17; do awk -v major=$v -f project.awk author/m.blood | sed -nE 's/^    (r\.a.*)/\1/p'; done | paste -s -d / -)"

# A mistake is reported at the author's own line and column, below annotations and after an inline one.
wrong() { awk -v major=17 -f project.awk "$1" > src/m.blood; blood check . 2>&1; }
sed 's/    r\.a$/    r.b/' author/m.blood > w1; wrong w1 > e1
has "a mistake below annotations: right place" "unknown_field.* at src/m.blood:$(grep -n '    r\.b' w1 | cut -d: -f1):5" e1
sed 's/-> i32 { n + m }/-> i32 { n + q }/' author/m.blood > w2; wrong w2 > e2
line=$(grep -n 'n + q' w2 | cut -d: -f1); bytes=$(LC_ALL=C awk '/n \+ q/ {print index($0, "+ q") + 2}' w2)
got=$(sed -nE "s|.*unbound_name.* at src/m.blood:$line:([0-9]+).*|\1|p" e2 | head -1)
is "after an inline annotation with a two-byte letter: column in bytes" "$bytes" "$got"

# Section 2.4: a closing line of one character cannot become a comment.
awk -v major=17 -f project.awk author/m.blood | sed 's|^//  Closes with|/// Closes with|' > src/m.blood
rejects "control: a doc above a blank line is refused" doc blood check .
