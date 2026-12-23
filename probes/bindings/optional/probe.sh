# proves: bindings 3.3: without the headers of GSSAPI, OpenSSL and ICU, stubs give the same bindings, less what depends on them
# needs: blood pg
. "$PROBES/bindings/common/common.sh"
generator "$WORK/bindgen"
bindings "$PG_BIN" "$PWD/built"
# Functions that a server without these libraries does not have. Say that it does, so that they are tried.
printf '%s\n' pg_GSS_error pg_store_delegated_credential be_gssapi_read icu_from_uchar >> built/exports
SERVER_INC=$INC SERVER_FLAGS=$FLAGS
note "this server and machine: $(grep -E 'stubbed|dropped' built/report.txt | paste -s -d ';' - || true)"

# As if the server had all three, whatever it really has.
OPTIONS="ENABLE_GSS HAVE_GSSAPI_GSSAPI_H USE_OPENSSL USE_ICU"
variant real $OPTIONS                          # stubs come last: only for what is not installed
FIRST=1 variant stubbed $OPTIONS      # stubs come first: as if none were installed
real=$(for l in gssapi/gssapi openssl/ssl unicode/ucol; do grep -q "^$l.h: stubbed" real/report.txt || echo "${l%/*}"; done | paste -s -d ' ' -)
[ -n "$real" ] || note "none of the three libraries has its headers here, so there is nothing to compare the stubs with"
note "$(grep -c 'only a stub declares' stubbed/report.txt) items refused: $(grep 'only a stub declares' stubbed/report.txt | cut -d: -f1 | paste -s -d ' ' -)"

# Control: without a stub or the real header there is nothing to bind.
mkdir -p absent/gssapi absent/openssl absent/unicode
for h in gssapi/gssapi openssl/ssl unicode/ucol; do echo '#error not installed' > "absent/$h.h"; done
rejects "control: with neither, the headers do not compile" "not installed" clang -I"$PWD/absent" $(cat real/flags) -fsyntax-only stubbed/all.h

has "the report names each stub" '^gssapi/gssapi.h: stubbed' stubbed/report.txt
has "Port is bound, with fields" 'pub fn Port\.remote_host\(' stubbed/src/fields.blood
has "so is ClientAuthentication_hook" 'fn ClientAuthentication_hook\(' stubbed/src/globals.blood
has "pg_gssinfo is opaque, because it holds a gss_buffer_desc" '^pg_gssinfo: opaque.*gss_buffer_desc' stubbed/report.txt
has "a function that takes a GSSAPI type is refused" '^pg_GSS_error: needs OM_uint32' stubbed/report.txt

# Everything the stubs gave must be exactly what the real headers give, except the opaque records.
for f in types fields services calls globals nodes; do comm -23 <(sort "stubbed/src/$f.blood") <(sort "real/src/$f.blood"); done | grep -v '^pub bundle Headers' > extra
opaque=$(sed -n 's/: opaque.*//p' stubbed/report.txt)
for r in $opaque; do sed -i.bak "/pub struct $r { priv opaque_: u8 }/d" extra; done
is "nothing else differs from the bindings made with the real headers of: $real" "" "$(head -5 extra)"

# The size of a stubbed type is made up. Make it another, and see that nothing changes.
mkdir -p larger/src
must "$WORK/bindgen" "$PWD/larger" "$PWD/stubbed/server" "$STUBS" "$PWD/stubbed/all.h" "$PWD/built/exports" /dev/null $(cat stubbed/flags) -DPGOOD_UNKNOWN_SIZE=64
is "the Blood does not depend on a made-up size" "" "$(for f in stubbed/src/*.blood stubbed/index.txt stubbed/report.txt; do cmp -s "$f" "larger/${f#*/}" || echo "$f"; done)"
object() { local o=$1; shift; must clang $(cat stubbed/flags) "$@" -g0 -O1 -fPIC -c -o "$o"; }
object 1.o stubbed/shims.c; cp 1.o small.o; object 1.o -DPGOOD_UNKNOWN_SIZE=64 stubbed/shims.c
is "nor do the compiled shims" same "$(cmp -s small.o 1.o && echo same || echo different)"
printf '#include "%s"\nint size = sizeof(pg_gssinfo);\n' "$PWD/stubbed/all.h" > size.c
object 1.o size.c; cp 1.o small.o; object 1.o -DPGOOD_UNKNOWN_SIZE=64 size.c
is "control: C that uses pg_gssinfo itself does" different "$(cmp -s small.o 1.o && echo same || echo different)"
