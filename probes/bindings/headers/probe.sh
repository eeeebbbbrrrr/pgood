# proves: bindings 3.3, B10: headers can be discovered; the fixed lists in common/headers.sh are what trial compiles find
# needs: blood pg
. "$PROBES/bindings/common/common.sh"
use_server "$PG_BIN"
candidates > candidates
note "$(all_headers | wc -l) headers, $(wc -l < candidates) candidates, $(bound | wc -l) bound"

# Each candidate alone, after postgres.h. Prints the header, and clang's first error.
start=$(now)
one='h=$1; shift; e=$(printf "#include \"postgres.h\"\n#include \"%s\"\n" "$h" | clang "$@" -x c -fsyntax-only -fno-caret-diagnostics - 2>&1) || printf "%s\t%s\n" "$h" "$(echo "$e" | sed -nE "s/^.*error: //p" | head -1)"'
xargs -P 4 -I{} bash -c "$one" _ {} $FLAGS < candidates | sort > failed
note "one compile per candidate: $(awk -v a="$start" -v b="$(now)" 'BEGIN { printf "%.1f", b - a }') s with 4 at a time"

# A header may fail because it is a fragment, which is so everywhere and listed, or because it needs a header
# that is not installed here and has no stub, which depends on the machine. Nothing else is expected.
grep -E "$FRAGMENTS" candidates > fragments
awk -F'\t' '$2 !~ /file not found$/ { print $1 }' failed > broken
awk -F'\t' '$2 ~ /file not found$/ { print $1 }' failed > missing
same "the headers that fail alone, with nothing missing, are the listed fragments" fragments broken
note "need something that is not installed: $(awk -F'\t' '$2 ~ /file not found$/ { print $1, "(" $2 ")" }' failed | paste -s -d ',' -)"

# The rest together.
start=$(now); settle all.h dropped
note "settle: $(awk -v a="$start" -v b="$(now)" 'BEGIN { printf "%.1f", b - a }') s"
runs "the bound headers compile together" clang $FLAGS -fsyntax-only all.h
is "only those with something missing were dropped" "$(paste -s -d ' ' missing)" "$(cut -f1 dropped | sort | paste -s -d ' ' -)"
bound | grep -vxFf <(cut -f1 dropped; echo) > kept
for h in $(candidates | grep -E "$CONFLICTS"); do
  # postgres_fe.h only breaks what comes after it; all_headers is sorted, so keep its place.
  { cat kept; echo "$h"; } | sort | umbrella > with.h
  if clang $FLAGS -fsyntax-only with.h > with.log 2>&1; then echo "$h" >> harmless; else echo "$h" >> harmful; fi
done
note "conflict on this server: $(paste -s -d ' ' harmful); harmless here: $(paste -s -d ' ' harmless 2>/dev/null)"
has "control: a listed conflict is one" 'regex/regcustom.h' harmful

# A header that needs an unknown library, as another packager or another extension might install.
mkdir -p extra/server; cp -RL "$INC/." extra/server; echo '#include <no_such_library.h>' > extra/server/utils/zz_extra.h
(INC=$PWD/extra/server FLAGS="-I$PWD/extra/server $FLAGS"; settle extra.h extra.dropped)
is "an unknown header that cannot compile is dropped, with the reason" "utils/zz_extra.h: 'no_such_library.h' file not found" "$(comm -13 <(sort dropped) <(sort extra.dropped) | sed 's/	/: /')"
