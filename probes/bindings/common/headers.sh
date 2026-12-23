# Which server headers to bind. Sourced by probes; needs FLAGS, INC and $WORK/bindgen (see common.sh).
# bindings/headers proves that these lists are what trial compiles find on every major.

# Not meant for extensions: frontend code, other platforms, LLVM, contrib, and big data tables.
# checksum_impl.h and checksum_block.h hold function bodies for one .c file to include.
# libpq-be-fe*.h are for code that calls libpq.
SKIP='^(fe_utils|port|jit|extension|snowball)/|^common/unicode_.*_table\.h$|win32|^rusagestub\.h$|^pg_config|^parser/gram\.h$|^storage/checksum_(impl|block)\.h$|^libpq/libpq-be-fe(-helpers)?\.h$'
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

# settle DIR   writes DIR/all.h, the umbrella of the bound headers, and makes it compile here. What a header
# that is not installed would declare is left out; DIR/unresolved.txt says what. Adds to FLAGS what is needed
# to compile DIR/all.h from now on. When nothing is missing this is a single compile.
settle() { mkdir -p "$1"; bound | umbrella > "$1/all.h"; resolve "$1"; }
resolve() { must "$WORK/bindgen" resolve "$1" "$INC" "$1/all.h" $FLAGS; FLAGS="$FLAGS -ivfsoverlay $1/overlay.yaml -idirafter $1/missing"; }
