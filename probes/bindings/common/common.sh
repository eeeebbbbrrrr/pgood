# Shared by the probes of this area: . "$PROBES/bindings/common/common.sh"
. "$PROBES/bindings/common/headers.sh"
. "$PROBES/bindings/common/macros.sh"

# use_server BIN   sets INC and FLAGS. Only preprocessor flags are kept: --cflags may be GCC's.
use_server() { INC=$("$1/pg_config" --includedir-server); FLAGS="$("$1/pg_config" --cppflags) -w -I$INC -I$PWD"; }

# Was the server built with assertions? FLAGS and INC must be set.
assertions() { printf '%s\n' $FLAGS | cat - "$INC/pg_config.h" | grep -qE '^(-D|#define )USE_ASSERT_CHECKING'; }
# Exact counts hold for one kind of build: macOS arm64, assertions on.
reference_build() { [ "$OS" = darwin ] && [ "$(uname -m)" = arm64 ] && assertions; }

# generator OUT      bindgen, compiled once for all tests
generator() { GEN=$(digest "$PROBES/../tool/bindgen")-$(digest "$PROBES/../tool/headers"); once "generator-$GEN" compile_generator; ln -sf "$MADE/bindgen" "$1"; copy_generator "$WORK"; }
copy_generator() { mkdir "$1/gen"; for p in headers bindgen; do mkdir "$1/gen/$p"; cp -R "$PROBES/../tool/$p/"* "$1/gen/$p"; done; echo 'Workspace { members: ["headers", "bindgen"] }' > "$1/gen/workspace.blood"; }
compile_generator() { copy_generator "$1"; (cd "$1/gen" && must blood build bindgen.main -o "$1/bindgen"); }
server_id() { echo "$1 $(ls -lL "$1/postgres") $GEN" | cksum | tr ' ' -; }      # of the server in BIN and of the generator

server_exports() { if [ "$OS" = darwin ]; then nm -gU "$1" | awk '{ print substr($3, 2) }'; else nm -D --defined-only "$1" | awk '{ sub(/@.*/, "", $3); print $3 }'; fi | sort -u; }

# bindings BIN DIR   writes a complete pgsys package for one server into DIR. A file `rules` in the
# current directory adds macros (tool/bindgen/src/rules.blood).
# The handwritten part of pgsys, without what pgood test adds.
fixed() { mkdir -p "$1/src"; cp "$PROBES"/../runtime/pgood/*.blood "$PROBES"/../tool/bindgen/base/*.blood "$1/src"; rm "$1/src/value.blood"; cp "$PROBES"/../runtime/c/pgood.? "$1"; }
bindings() { use_server "$1"; once "bindings-$(server_id "$1")-$(cat $([ -f rules ] && echo rules) < /dev/null | cksum | tr ' ' -)" write_bindings "$1"
  mkdir -p "$2"; cp -R "$MADE/." "$2"; FLAGS="$FLAGS -I$2 -ivfsoverlay $2/overlay.yaml -idirafter $2/missing"; }
write_bindings() { mkdir -p "$2/src"; FLAGS="$FLAGS -I$2"
  fixed "$2"
  cat $([ -f rules ] && echo rules) < /dev/null > "$2/rules"
  settle "$2"
  sort_macros "$2/all.h" "$2/macros"
  server_exports "$1/postgres" > "$2/exports"
  "$WORK/bindgen" "$2" "$INC" "$2/all.h" "$2/exports" "$2/macros/integers" $FLAGS > "$2/log" 2>&1 || { bad "bindgen" "$(head -30 "$2/log")"; return 1; }; }

# variant DIR OPTION|-OPTION..   the package that a build of the current server with these options in pg_config.h
# switched on, or off, would give. Expects $PWD/built from `bindings`, and SERVER_INC and SERVER_FLAGS, its INC and
# FLAGS. If PREPARE is set, it is run with the copy of the server's headers, to change them. MORE is for more flags.
# No constants unless MACROS is set: some exist only with an option.
variant() { local n=$1 o edit=; shift; mkdir -p "$n/src"; cp built/*.h built/rules "$n"; cp -RL "$SERVER_INC" "$n/server"
  for o in "$@"; do edit="$edit -e /^-D${o#-}(=|\$)/d"; sed -i.bak -E "/^#define ${o#-} /d" "$n/server/pg_config.h"
    case $o in -*) ;; *) echo "#define $o 1" >> "$n/server/pg_config.h" ;; esac; done
  [ -z "${PREPARE:-}" ] || $PREPARE "$n/server"
  (INC=$PWD/$n/server
   FLAGS="${MORE:-} $(printf '%s\n' $SERVER_FLAGS | sed -E $edit -e "s|^-I$SERVER_INC\$|-I$INC|" -e "s|$PWD/built|$PWD/$n|")"
   FLAGS=${FLAGS%%-ivfsoverlay*}; settle "$PWD/$n"; echo "$FLAGS" > "$n/flags"
   if [ -n "${MACROS:-}" ]; then sort_macros "$PWD/$n/all.h" "$n/macros"; else mkdir "$n/macros"; : > "$n/macros/integers"; fi
   "$WORK/bindgen" "$PWD/$n" "$INC" "$PWD/$n/all.h" "$PWD/built/exports" "$n/macros/integers" $FLAGS > "$n/log" 2>&1 || { bad "bindgen $n" "$(head -30 "$n/log")"; exit 1; }) || exit 1; fixed "$n"; }

# measure LABEL CMD..   runs CMD, which must succeed, and notes its time and peak memory
measure() { local l=$1 t=$WORK/measure mem=; shift
  local start; start=$(now)
  if [ "$OS" = darwin ]; then /usr/bin/time -l "$@" > "$t" 2>&1; elif [ -x /usr/bin/time ]; then /usr/bin/time -v "$@" > "$t" 2>&1; else "$@" > "$t" 2>&1; fi || { bad "$l" "$(head -30 "$t")"; exit 1; }
  mem=$(awk '/maximum resident/ { printf ", %d MB", $1 / 1048576 } /Maximum resident/ { printf ", %d MB", $NF / 1024 }' "$t")
  note "$l: $(awk -v a="$start" -v b="$(now)" 'BEGIN { printf "%.1f", b - a }') s$mem"; }
now() { perl -MTime::HiRes=time -e 'printf "%.3f", time'; }
