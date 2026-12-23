# proves: bindings 3.3, B10: headers can be discovered; the fixed lists in common/headers.sh are what trial compiles find
# needs: blood pg
. "$PROBES/bindings/common/common.sh"
generator "$WORK/bindgen"
use_server "$PG_BIN"
candidates > candidates
note "$(all_headers | wc -l) headers, $(wc -l < candidates) candidates, $(bound | wc -l) bound"

# Each candidate alone, after postgres.h. Prints the header, and clang's first error.
start=$(now)
one='h=$1; shift; e=$(printf "#include \"postgres.h\"\n#include \"%s\"\n" "$h" | clang "$@" -x c -fsyntax-only -fno-caret-diagnostics - 2>&1) || printf "%s\t%s\n" "$h" "$(echo "$e" | sed -nE "s/^.*error: //p" | head -1)"'
xargs -P 4 -I{} bash -c "$one" _ {} $FLAGS < candidates | sort > failed
note "one compile per candidate: $(awk -v a="$start" -v b="$(now)" 'BEGIN { printf "%.1f", b - a }') s with 4 at a time"

# A header may fail because it is a fragment, which is so everywhere and listed, or because it includes one that
# is not installed here, which depends on the machine. Nothing else is expected.
grep -E "$FRAGMENTS" candidates > fragments
awk -F'\t' '$2 !~ /file not found$/ { print $1 }' failed > broken
same "the headers that fail alone, with nothing missing, are the listed fragments" fragments broken
note "include something that is not installed: $(awk -F'\t' '$2 ~ /file not found$/ { print $1, "(" $2 ")" }' failed | paste -s -d ',' -)"

# The rest together, repaired if something is missing.
PLAIN=$FLAGS
start=$(now); settle "$PWD/out"
note "resolve: $(awk -v a="$start" -v b="$(now)" 'BEGIN { printf "%.1f", b - a }') s, $(grep -c '^header' out/unresolved.txt) headers missing, $(grep -c '^decl' out/unresolved.txt) declarations taken out"
runs "the bound headers compile together" clang $FLAGS -fsyntax-only out/all.h
# One header at a time shows only the first that each lacks, so there can be more.
is "the headers that they failed for are among the missing" "" "$(comm -23 <(sed -nE "s/.*'(.*)' file not found$/\1/p" failed | sort -u) <(sed -n 's/^header	//p' out/unresolved.txt | sort) | paste -s -d ' ' -)"
is "no header is dropped" "" "$(grep '^drop' out/unresolved.txt)"
for h in $(candidates | grep -E "$CONFLICTS"); do
  # postgres_fe.h only breaks what comes after it; all_headers is sorted, so keep its place.
  { bound; echo "$h"; } | sort | umbrella > with.h
  if clang $FLAGS -fsyntax-only with.h > with.log 2>&1; then echo "$h" >> harmless; else echo "$h" >> harmful; fi
done
note "conflict on this server: $(paste -s -d ' ' harmful); harmless here: $(paste -s -d ' ' harmless 2>/dev/null)"
has "control: a listed conflict is one" 'regex/regcustom.h' harmful

# A header that conflicts with the rest and is in no list, as a new minor release might bring.
mkdir -p extra/server; cp -RL "$INC/." extra/server; echo 'typedef struct Oid { int x; } Oid;' > extra/server/utils/zz_extra.h
(INC=$PWD/extra/server FLAGS="-I$PWD/extra/server $PLAIN"; settle "$PWD/conflict")
is "an unlisted conflict is dropped, with the reason" 1 "$(grep -c '^drop	utils/zz_extra.h	typedef redefinition' conflict/unresolved.txt)"
