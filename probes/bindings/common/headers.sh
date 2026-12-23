# Which server headers to bind. Sourced by probes; needs FLAGS and INC (see common.sh).
# bindings/headers proves that these lists are what trial compiles find on every major.

# Not meant for extensions: frontend code, other platforms, LLVM, contrib, and big data tables.
# checksum_impl.h and checksum_block.h hold function bodies for one .c file to include.
# libpq-be-fe*.h are for code that calls libpq. common/openssl.h is two macros whose values depend on the version of OpenSSL.
SKIP='^(fe_utils|port|jit|extension|snowball)/|^common/unicode_.*_table\.h$|win32|^rusagestub\.h$|^pg_config|^parser/gram\.h$|^storage/checksum_(impl|block)\.h$|^common/openssl\.h$|^libpq/libpq-be-fe(-helpers)?\.h$'
# PL/Perl, PL/Python and PL/Tcl install theirs too. With Perl's headers present they would compile,
# and redefine half of libc.
SKIP="$SKIP"'|^(plperl|plpython|plpy_|pltcl|ppport)[a-z_]*\.h$'
# Do not compile alone: lists to include inside a macro, and frontend headers.
FRAGMENTS='^(access/rmgrlist|catalog/syscache_info|nodes/nodetags|parser/kwlist|postmaster/proctypelist|regex/regerrs|storage/(checksum_block_internal|lwlocklist|subsystemlist)|tcop/cmdtaglist)\.h$'
# Compile alone but not beside the others.
CONFLICTS='^(postgres_fe|catalog/syscache_ids|regex/regcustom|regex/regguts)\.h$'

all_headers() { (cd "${INC:?}" && find . -name '*.h' | sed 's|^\./||' | sort); }
candidates()  { all_headers | grep -vE "$SKIP"; }
bound()       { candidates | grep -vE "$FRAGMENTS" | grep -vE "$CONFLICTS"; }
umbrella()    { echo '#include "postgres.h"'; sed 's/.*/#include "&"/'; }      # header names on stdin

# settle OUT.h DROPPED   writes the umbrella of the bound headers. One that cannot compile on this machine,
# usually because it needs a library that is not installed and has no stub, is dropped, and named in
# DROPPED with clang's reason. When nothing is missing this is a single compile.
settle() { local n why; bound | umbrella > "$1"; : > "$2"
  while ! clang $FLAGS -fsyntax-only -ferror-limit=1 -fno-caret-diagnostics "$1" > "$WORK/settle.log" 2>&1; do
    # clang names the outermost include first.
    n=$(sed -nE "s|^(In file included from )?$1:([0-9]+):.*|\2|p" "$WORK/settle.log" | head -1)
    why=$(sed -nE 's/^.*error: //p' "$WORK/settle.log" | head -1)
    if [ -z "$n" ] || [ "$n" -le 1 ]; then bad "settle: clang fails, but in no header" "$(head -20 "$WORK/settle.log")"; exit 1; fi
    printf '%s\t%s\n' "$(sed -n "${n}s/.*\"\(.*\)\"/\1/p" "$1")" "$why" >> "$2"
    sed "${n}d" "$1" > "$1.next"; mv "$1.next" "$1"
  done; }
