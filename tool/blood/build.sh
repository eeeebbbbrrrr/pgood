#!/usr/bin/env bash
# Builds the Blood that PGOOD needs, from the commit in ./pin, with a released Blood.
#   SEED=/path/to/blood tool/blood/build.sh [DIR]
# DIR defaults to .dev/blood-<commit> in this repository. SEED defaults to the `blood` on PATH. BLOOD_JOBS limits the
# cores. The source stays in DIR/src.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); . "$here/pin"
out=${1:-$here/../../.dev/blood-${BLOOD_COMMIT:0:7}}; seed=${SEED:-$(command -v blood || true)}
case $("${seed:-false}" --version 2>/dev/null || true) in "blood $BLOOD_SEED "*) ;; *)
  echo "This needs Blood $BLOOD_SEED to compile with. Install that release from https://github.com/anomalyco/blood, and set SEED to its \`blood\`." >&2; exit 2 ;; esac
[ ! -e "$out" ] || { echo "$out exists already" >&2; exit 2; }
mkdir -p "$out.new"; new=$(cd "$out.new" && pwd); w=$new/work; src=$new/src; export BLOOD_STD_STORE=0
[ -d "$src" ] || { git init -q "$src"; git -C "$src" fetch -q --depth 1 "$BLOOD_REPOSITORY" "$BLOOD_COMMIT"; git -C "$src" -c advice.detachedHead=false checkout -q FETCH_HEAD; }
rm -rf "$w"; mkdir -p "$w/dev/pkg" "$w/dev/apps"

sh "$src/tools/stage-bootstrap-ws.sh" "$w/ws"
(cd "$w/ws"; "$seed" --db "$w/db" build blood.drive.main -o "$new/blood"
 [ "$(uname -s)" = Darwin ] || strip "$new/blood"          # before the store, which is sealed against this very file
 "$new/blood" build --std-store "$new/std-store")

# `blood-dev`, and what the release archive has beside the compiler
cp -R "$src/std" "$w/dev/std"; cp -R "$src/pkg/binfmt" "$src/pkg/tar" "$w/dev/pkg"; cp -R "$src/apps/bdev" "$w/dev/apps"
echo 'Workspace { members: ["std", "pkg/binfmt", "pkg/tar", "apps/bdev"] }' > "$w/dev/workspace.blood"
(cd "$w/dev"; "$new/blood" --db "$w/dev-db" build bdev.main -o "$new/blood-dev")
cp "$src"/{LICENSE,UNICODE-LICENSE.txt,THIRD-PARTY-NOTICES.md} "$new"
sh "$src/tools/stage-compiler-share.sh" --stage --root "$src" --version "$BLOOD_SEED" --bdev "$new/blood-dev" --share-out "$new/share" --readme-out "$new/README.md"

# Its version number is that of the release, so this file tells them apart.
echo "$BLOOD_COMMIT $("$new/blood" --version)" > "$new/pin"
rm -rf "$w"; mv "$new" "$out"; out=$(cd "$out" && pwd)
echo "Built. Put it first on your PATH:"; echo "  export PATH=\"$out:\$PATH\""
