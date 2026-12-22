#!/bin/sh
# usage: sh run.sh    (needs blood and clang on PATH; no Postgres)
# Builds the right program and runs it, then checks that every program in reject/ is refused.
cd "$(dirname "$0")" || exit 1
S=$(mktemp -d "${TMPDIR:-/tmp}/pgshapeXXXX"); trap 'rm -rf "$S"' EXIT
cp -R src package.blood m.c "$S"
for mode in --dev --release; do
    (cd "$S" && blood build . --emit staticlib $mode -o l.a >log 2>&1 && clang -w m.c l.a -o m && ./m) || { cat "$S/log"; exit 1; }
done
bad=0
for f in reject/*.blood; do
    want=$(sed -n '1s/.*expect: //p' "$f")
    rm -rf "$S/r"; mkdir "$S/r"; cp -R src package.blood "$S/r"; printf 'namespace ext\n' >"$S/r/src/w.blood"; sed 1d "$f" >>"$S/r/src/w.blood"
    out=$(cd "$S/r" && blood check . 2>&1) && { echo "ACCEPTED $f"; bad=1; continue; }
    case $out in *"$want"*) echo "ok       $f ($want)" ;; *) echo "OTHER    $f: $(echo "$out" | grep -m1 rejected)"; bad=1 ;; esac
done
exit $bad
