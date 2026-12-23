# proves: A7, A15: use after delete is refused through locals, Vec, Map, enums, callees and closures; five known holes, each shown reading freed memory
# needs: blood
awk '/^===/ {n++; f = sprintf("p%02d", n); print substr($0, 5) > (f ".title"); next} n {print > (f ".txt")}' programs.txt
program() {   # program FILE [twin]: write src/w.blood
  { echo 'namespace ext'
    if grep -q '^whole' "${1%.txt}.title"; then cat "$1"; else
      grep -q '^--$' "$1" && sed '/^--$/,$d' "$1"
      echo 'pub fn w(cx: pgood.Context) -> u64 needs { pgood.Mem } {'; echo '    let ch = cx.child()'
      if grep -q '^--$' "$1"; then sed '1,/^--$/d' "$1"; else cat "$1"; fi | awk -v twin="${2:-}" -v d='pgood.Mem.delete(move ch)' '
        $0 == "DELETE" && twin {held = 1; next}
        held {print "    let last = " $0 "\n    " d "\n    last"; held = 0; next}
        {sub(/^DELETE$/, d); print "    " $0}'
      echo '}'; fi; } > src/w.blood; }
compile() { blood build . --emit staticlib "--$MODE" -o l.a; }   # `build` checks each instance of a generic again, so it refuses more than `check`
execute() { must ${CC:-clang} -w main.c l.a -o m; ./m; }

for t in p*.title; do
  f=${t%.title}.txt; title=$(cat "$t"); label=${title#*: }; code=${title%%: *}; code=${code#whole }; code=${code% limit}
  if [ "$code" = hole ]; then   # expected to be accepted today; a failure here means Blood fixed it, so the lint in 00 section 4.3 can go
    program "$f"; must compile; is "HOLE, still open: $label" "result 77, stale reads 1" "$(execute)"
  elif [ "$code" = weak ]; then   # why an API that invalidates must write a field or go through a service operation
    program "$f"; must compile; is "control: accepted, and stale: $label" "result 77, stale reads 1" "$(execute)"
  else
    program "$f"; rejects "refused: $label" "$code" compile
  fi
  case $title in whole*) ;;
  *limit:*) program "$f" twin; runs "  check accepts the correct program" blood check .; rejects "  LIMIT: build refuses it too" "BIR ownership rule" compile ;;
  *) program "$f" twin
    if o=$(compile 2>&1); then is "  control: read first, then delete" "result 3, stale reads 0" "$(execute)"; else bad "  control for: $label" "$o"; fi ;; esac
done

cat > src/w.blood <<'X'   # the last row of the table in 00 section 4.3
namespace ext
fn f(cx: pgood.Context) -> pgood.Text from { cx } needs { pgood.Mem } {
    let ch = cx.child()
    defer pgood.Mem.delete(move ch)
    cx.text(ch.text("abc").as_str())
}
pub fn w(cx: pgood.Context) -> u64 needs { pgood.Mem } { f(cx).length() }
X
must compile; is "accepted: copy from the child into the parent, delete the child, return the copy" "result 3, stale reads 0" "$(execute)"
