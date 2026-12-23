# Shared by the probes of this area: . "$PROBES/bindings/common/common.sh"
. "$PROBES/bindings/common/headers.sh"
. "$PROBES/bindings/common/macros.sh"

# use_server BIN   sets INC and FLAGS. Only preprocessor flags are kept: --cflags may be GCC's.
# The stubs come after every other directory, so a library's own headers win where they are installed.
STUBS=$PROBES/bindings/common/stub
use_server() { INC=$("$1/pg_config" --includedir-server); FLAGS="$("$1/pg_config" --cppflags) -w -I$INC -I$PWD -idirafter $STUBS"; }

# Was the server built with assertions? FLAGS and INC must be set.
assertions() { printf '%s\n' $FLAGS | cat - "$INC/pg_config.h" | grep -qE '^(-D|#define )USE_ASSERT_CHECKING'; }
# Exact counts hold for one kind of build: macOS arm64, assertions on.
reference_build() { [ "$OS" = darwin ] && [ "$(uname -m)" = arm64 ] && assertions; }

# generator OUT      builds bindgen
generator() { cp -R "$PROBES/bindings/common/gen" "$WORK/gen"; (cd "$WORK/gen" && must blood build -o "$1"); }

server_exports() { if [ "$OS" = darwin ]; then nm -gU "$1" | awk '{ print substr($3, 2) }'; else nm -D --defined-only "$1" | awk '{ sub(/@.*/, "", $3); print $3 }'; fi | sort -u; }

# bindings BIN DIR   writes a complete pgsys package for one server into DIR
bindings() { use_server "$1"; mkdir -p "$2/src"
  FLAGS="$FLAGS -I$2"
  cp "$PROBES"/bindings/common/gen/base/*.blood "$2/src"; cp "$PROBES/bindings/common/gen/base/guard.h" "$2"
  settle "$2/all.h" "$2/dropped"
  sort_macros "$2/all.h" "$2/macros"
  server_exports "$1/postgres" > "$2/exports"
  "$WORK/bindgen" "$2" "$INC" "$STUBS" "$2/all.h" "$2/exports" "$2/macros/integers" $FLAGS > "$2/log" 2>&1 || { bad "bindgen" "$(head -30 "$2/log")"; exit 1; }
  sed 's/	/: header dropped: /' "$2/dropped" >> "$2/report.txt"; }

# variant DIR OPTION|-OPTION..   the package that a build of the current server with these options in pg_config.h
# switched on, or off, would give. Expects $PWD/built from `bindings`. FIRST=1 puts the stubs before real headers.
# No constants (/dev/null): some exist only with an option.
variant() { local n=$1 o flags edit= first=; shift; mkdir -p "$n/src"; cp built/*.h "$n"; cp -RL "$SERVER_INC" "$n/server"
  for o in "$@"; do edit="$edit -e /^-D${o#-}(=|\$)/d"; sed -i.bak -E "/^#define ${o#-} /d" "$n/server/pg_config.h"
    case $o in -*) ;; *) echo "#define $o 1" >> "$n/server/pg_config.h" ;; esac; done
  # clang ignores a -I directory that is also given as -idirafter, so that has to go.
  if [ -n "${FIRST:-}" ]; then first=-I$STUBS edit="$edit -e /^-idirafter$/,/stub$/d"; fi
  flags="$first $(printf '%s\n' $SERVER_FLAGS | sed -E $edit -e "s|^-I$SERVER_INC\$|-I$PWD/$n/server|" -e "s|^-I$PWD/built\$|-I$PWD/$n|")"
  (INC=$PWD/$n/server FLAGS=$flags; settle "$PWD/$n/all.h" "$n/dropped") || exit 1
  echo "$flags" > "$n/flags"
  must "$WORK/bindgen" "$PWD/$n" "$PWD/$n/server" "$STUBS" "$PWD/$n/all.h" "$PWD/built/exports" /dev/null $flags; }

# measure LABEL CMD..   runs CMD, which must succeed, and notes its time and peak memory
measure() { local l=$1 t=$WORK/measure mem=; shift
  local start; start=$(now)
  if [ "$OS" = darwin ]; then /usr/bin/time -l "$@" > "$t" 2>&1; elif [ -x /usr/bin/time ]; then /usr/bin/time -v "$@" > "$t" 2>&1; else "$@" > "$t" 2>&1; fi || { bad "$l" "$(head -30 "$t")"; exit 1; }
  mem=$(awk '/maximum resident/ { printf ", %d MB", $1 / 1048576 } /Maximum resident/ { printf ", %d MB", $NF / 1024 }' "$t")
  note "$l: $(awk -v a="$start" -v b="$(now)" 'BEGIN { printf "%.1f", b - a }') s$mem"; }
now() { perl -MTime::HiRes=time -e 'printf "%.3f", time'; }
