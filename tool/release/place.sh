#!/bin/sh
# Builds aorta and puts together the directory that a user has of it. install.sh runs this.
#   tool/release/place.sh BLOOD-DIR DIR
# BLOOD-DIR is what tool/blood/build.sh made. DIR links to it if both are below one directory of aorta, as ../../blood/<commit>.
set -eu
[ $# = 2 ] || { sed -n '2,4s/^# *//p' "$0"; exit 2; }
root=$(cd "$(dirname "$0")/../.." && pwd); blood=$(cd "$1" && pwd); mkdir "$2"; to=$(cd "$2" && pwd)
commit=$(sed -n 's/^BLOOD_COMMIT=//p' "$root/tool/blood/pin")
[ "$commit" = "$(cut -d' ' -f1 "$blood/pin")" ] || { echo "$blood is not the Blood that tool/blood/pin names" >&2; exit 2; }
mkdir -p "$to/bin" "$to/tool/bindgen" "$to/licenses/blood"
(cd "$root/tool" && "$blood/blood" pkg fetch && "$blood/blood" build aorta.main --release -o "$to/bin/aorta")
cp -R "$root/rules" "$root/templates" "$root/runtime" "$to"; rm -rf "$to/runtime/tests"; cp -R "$root/tool/bindgen/base" "$to/tool/bindgen/base"
ln -s "../../blood/$commit" "$to/blood"
cp "$root/LICENSE" "$to/licenses/Aorta"; cp "$blood/LICENSE" "$blood/THIRD-PARTY-NOTICES.md" "$blood/UNICODE-LICENSE.txt" "$to/licenses/blood"
sed -n 's/^pub const VERSION: str = "\(.*\)"$/\1/p' "$root/tool/base/src/version.blood" > "$to/VERSION"
