#!/bin/sh
# Makes the archive that people install (docs/plan/06, section 12.4), for the machine that this runs on.
#   tool/release/archive.sh BLOOD-DIR OUT-DIR
# BLOOD-DIR is what tool/blood/build.sh made. Linux archives come from ./linux, which runs this in an old enough system.
set -eu
[ $# = 2 ] || { sed -n '2,4s/^# *//p' "$0"; exit 2; }
root=$(cd "$(dirname "$0")/../.." && pwd); blood=$(cd "$1" && pwd); mkdir -p "$2"; out=$(cd "$2" && pwd)
version=$(sed -n 's/^pub const VERSION: str = "\(.*\)"$/\1/p' "$root/tool/base/src/version.blood")
case $(uname -s)-$(uname -m) in
  Darwin-arm64) host=macos-arm64 ;; Linux-x86_64) host=linux-x86_64 ;; Linux-aarch64) host=linux-arm64 ;;
  *) echo "there is no PGOOD for $(uname -s) on $(uname -m)" >&2; exit 2 ;; esac
[ "$(sed -n 's/^BLOOD_COMMIT=//p' "$root/tool/blood/pin")" = "$(cut -d' ' -f1 "$blood/pin")" ] || { echo "$blood is not the Blood that tool/blood/pin names" >&2; exit 2; }

name=pgood-$version-$host; to=$out/$name; rm -rf "$to"; mkdir -p "$to/bin" "$to/tool/bindgen" "$to/licenses/blood"
# Without BLOOD_CPU the program would need AVX2 on x86-64.
(cd "$root/tool" && "$blood/blood" pkg fetch >/dev/null && BLOOD_CPU=generic "$blood/blood" build pgood.main --release -o "$to/bin/pgood")
# Only what git has, so that nothing else of a developer's checkout gets in.
files() { if [ -e "$root/.git" ]; then git -C "$root" ls-files "$@"; else (cd "$root" && find "$@" -type f); fi; }
files runtime/c runtime/pgood runtime/testing rules templates tool/bindgen/base | (cd "$root" && tar cf - -T -) | tar xf - -C "$to"
# The file times in Blood's store say that it has been checked, so they must stay as they are.
mkdir "$to/blood"; cp -Rp "$blood/blood" "$blood/std-store" "$blood/share" "$blood/pin" "$to/blood"
mkdir -p "$to/blood/src/pkg/verify"; cp "$blood"/src/pkg/verify/*.blood "$to/blood/src/pkg/verify"; rm "$to"/blood/src/pkg/verify/*_tests.blood
cp "$root/LICENSE" "$to/licenses/PGOOD"; cp "$blood/LICENSE" "$blood/THIRD-PARTY-NOTICES.md" "$blood/UNICODE-LICENSE.txt" "$to/licenses/blood"
echo "$version" > "$to/VERSION"

if grep -rlaE "$root/|$blood/|${HOME:-/nowhere}/" "$to"; then echo "these files name a directory of this machine" >&2; exit 1; fi
owner="--owner=0 --group=0"; if [ "$host" = macos-arm64 ]; then owner="--uid 0 --gid 0 --no-xattrs --no-mac-metadata"; fi
(cd "$out" && COPYFILE_DISABLE=1 tar --format=pax $owner -cf - "$name" | gzip -9 > "$name.tar.gz")
cd "$out" && { command -v sha256sum >/dev/null && sha256sum "$name.tar.gz" || shasum -a 256 "$name.tar.gz"; } > "$name.tar.gz.sha256"
chmod -R u+w "$to"; rm -rf "$to"
ls -l "$name.tar.gz"; cat "$name.tar.gz.sha256"
