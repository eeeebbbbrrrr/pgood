# proves: TOOLING-P8, 06 section 6.1: rebuilding costs little when nothing or only a comment changed, archives are reproducible, and projects that build at once with one shared Blood cache do not disturb each other, even when some are killed
# needs: blood
sum() { cksum < "$1" | tr ' ' -; }
ms() { local a b; a=$(date +%s%N 2>/dev/null); case $a in *N) a=$(($(date +%s) * 1000000000)) ;; esac; "$@" > ms.log 2>&1 || bad "setup: $*" "$(cat ms.log)"; b=$(date +%s%N); case $b in *N) b=$(($(date +%s) * 1000000000)) ;; esac; T=$(((b - a) / 1000000)); }
build() { blood build glue --emit staticlib --release -o "$1"; }
export XDG_CACHE_HOME=$WORK/cache-a
ms build 1.a; cold=$T; ms build 2.a; same=$T
echo '// a comment' >> core/src/core.blood; ms build 3.a; comment=$T
note "cold $cold ms (with an empty Blood cache), nothing changed $same ms, a comment $comment ms; store $(du -sm .blood | cut -f1) MB, cache $(du -sm "$XDG_CACHE_HOME" 2>/dev/null | cut -f1) MB"
is "a comment does not change the archive" "$(sum 1.a)" "$(sum 3.a)"
rm -rf .blood; build 4.a > out 2>&1; is "nor does deleting the store" "$(sum 1.a)" "$(sum 4.a)"
sed 's/{ a + b }/{ a + b + 1 }/' core/src/core.blood > n; mv n core/src/core.blood; build 5.a > out 2>&1
[ "$(sum 1.a)" != "$(sum 5.a)" ] && ok "control: a change in the code does" || bad "control: a change in the code does"
must ${CC:-clang} -o t main.c 5.a; is "control: and the program shows it" 43 "$(./t)"
root=$(pwd -P); build 6.a > out 2>&1; blood build glue --emit staticlib --release --symbols -o 7.a > out 2>&1
lacks "an archive without line tables does not name the workspace" "$root" 6.a; has "one with them does" "$root" 7.a

# Eight projects start together on a new shared cache; every other one is killed on the way and built again.
export XDG_CACHE_HOME=$WORK/cache-b; r=1; bad=0; cut=0
while [ $r -le 3 ]; do rm -rf "$XDG_CACHE_HOME"; i=1; pids=()
  while [ $i -le 8 ]; do d=$WORK/p$r-$i; mkdir "$d"; cp -R workspace.blood core glue "$d"; rm -rf "$d/.blood"
    (cd "$d" && exec blood build glue --emit staticlib --release -o o.a) > "$d.log" 2>&1 & pids[$i]=$!; i=$((i+1)); done
  sleep 0.$((r * 2)); for i in 2 4 6 8; do kill -9 "${pids[$i]}" 2>/dev/null; done; wait 2>/dev/null; for i in 2 4 6 8; do [ -f "$WORK/p$r-$i/o.a" ] || cut=$((cut+1)); done
  for i in 1 2 3 4 5 6 7 8; do d=$WORK/p$r-$i; [ $((i % 2)) = 0 ] && (cd "$d" && blood build glue --emit staticlib --release -o o.a) > "$d.log" 2>&1
    [ -f "$d/o.a" ] && [ "$(sum "$d/o.a")" = "$(sum 5.a)" ] || { bad=$((bad+1)); tail -3 "$d.log"; }; rm -rf "$d"; done; r=$((r+1)); done
note "$cut of 12 were stopped before they had finished"; [ $cut -gt 0 ] && ok "some builds were interrupted" || bad "some builds were interrupted"
is "all 24 end with the same archive" 0 $bad
