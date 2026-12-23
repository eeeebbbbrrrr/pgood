# proves: bindings 3.3: what needs a library that is not installed is left out, nothing else is, and nothing is guessed; no library is known by name
# needs: blood pg
. "$PROBES/bindings/common/common.sh"
generator "$WORK/bindgen"
bindings "$PG_BIN" "$PWD/built"
SERVER_INC=$INC SERVER_FLAGS=$FLAGS
note "on this machine: $(grep '^warning' built/log | paste -s -d ' ' - || true)"
# The server's trace points are over a hundred macros and variables, so not those.
names_out() { grep -E "$2" "$1/report.txt" | cut -d: -f1 | grep -vE '^(TRACE_POSTGRESQL|postgresql)_' | sort -u | paste -s -d ' ' - || true; }
note "left out: $(names_out built 'left out|asks about|dropped')"

# ---- an invented library
invent() { cp -R invented/server/. "$1"
  # Far more errors than the 20 after which clang stops by default.
  { echo '#include <invented/widget.h>'; for i in $(seq 120); do echo "typedef struct ZzMany$i { wdg_t$i *p; int n; } ZzMany$i; typedef struct ZzNone$i { wdg_t$i v; } ZzNone$i;"; done; } > "$1/utils/zz_many.h"; }
for i in $(seq 120); do echo "typedef struct wdg_t$i { int x; } wdg_t$i;"; done >> invented/lib/invented/base.h
PREPARE=invent MACROS=1; variant absent
MORE="-I$PWD/invented/lib"; variant present; MORE=

defines() { sed -nE 's/^(@.*)?pub (struct|const) ([A-Za-z0-9_]+).*/\3/p; s/^pub fn ([A-Za-z0-9_.]+)\(.*/\1/p' "$1"/src/{types,fields,calls,constants}.blood | sort -u; }
defines absent > a; defines present > p
grep -E '^(Zz|zz_|ZZ_|wdg_|WDG_)' a | grep -v '^ZzMany' > got
cat > want <<'W'
ZZ_INSIDE
ZZ_PLAIN
ZzFar
ZzFar.n
ZzLater
ZzLater.w
ZzPlain
ZzPlain.a
ZzPointer
ZzPointer.after
ZzPointer.before
zz_attribute
zz_far
zz_plain
W
same "left is what does not need the library" want got
for x in ZzPointer.widget ZzPointer.callback ZzPointer.maker ZzPointer.pair ZzValue ZzHolder.v ZzTagged ZzSized.a ZzEnum ZZ_LIMIT ZzAliased ZzChoice.wide ZZ_CHOSEN ZzPacked.b ZzNew ZzFar.holder ZzFar.tagged zz_widget zz_id zz_holder zz_size zz_red zz_calls zz_forward zz_late ZzNone7.v wdg_widget.colour; do grep -qxF "$x" p || echo "$x"; done > lost
is "with the library installed everything is back" "" "$(cat lost)"
is "120 unknown types at once" "120 0" "$(grep -c '^ZzMany[0-9]*\.n$' a) $(grep -c '^ZzNone' a)"
lacks "what no header of Postgres mentions is not bound, installed or not" -i <(cat a p | grep -i unwanted; echo none)
is "control: the library declares it" 1 "$(grep -c '^extern int wdg_unwanted_global' invented/lib/invented/widget.h)"

at() { awk -F'\t' -v n="$2" '$2 == n { print $3 }' "$1/index.txt"; }
is "the fields that are left are where C has them" "$(at present ZzPointer.after) $(at present ZzFar.n)" "$(at absent ZzPointer.after) $(at absent ZzFar.n)"
# Controls: what a generator that guesses would have said.
offset() { printf '#include "postgres.h"\n#include <stddef.h>\n%s\n#include "utils/zz_invented.h"\n#include <stdio.h>\n#undef printf\nint main(void) { printf("%%zu\\n", (size_t) (%s)); return 0; }\n' "$1" "$2" > guess.c
  clang -w -Iempty -I"$PWD/absent/server" $(cat plainflags) -o guess guess.c 2> guess.log && ./guess || head -3 guess.log; }
mkdir -p empty/invented; for h in widget late; do : > "empty/invented/$h.h"; done; "$PG_BIN/pg_config" --cppflags > plainflags
guess='typedef struct { char x; } wdg_widget, wdg_id, wordexp_t; typedef int wdg_base; typedef int wdg_colour; enum wdg_shape { WDG_ROUND, WDG_RED }; #define WDG_MAX 1'
guess=$(echo "$guess" | sed 's/ #/\
#/')
sed -i.bak -e '/^static inline int zz_id/d' -e 's/ WDG_NOTHROW//' -e '/^#if WDG_VERSION/,/^#endif/d' absent/server/utils/zz_invented.h
is "control: a made-up size puts a field of ZzValue elsewhere" "4 not $(at present ZzValue.after)" "$(offset "$guess" 'offsetof(ZzValue, after)') not 32"
is "control: C takes ZzPacked without its attribute, with another size" "8 not $(at present ZzPacked | cut -d/ -f1)" "$(offset "$guess" 'sizeof(struct ZzPacked)') not 5"
is "control: and ZzChoice without the member" "8 not $(at present ZzChoice | cut -d/ -f1)" "$(offset "$guess" 'sizeof(ZzChoice)') not 24"
mv absent/server/utils/zz_invented.h.bak absent/server/utils/zz_invented.h

# whole DIR: C and Blood accept everything generated
whole() { runs "$1: C accepts every shim" clang $(cat "$1/flags") -fsyntax-only "$1/shims.c"; (cd "$1" && runs "$1: Blood accepts all of it, and sizes are C's" blood test); rm -rf "$1/.blood"; }
whole absent
is "one warning for each missing header, with a count" "invented/late.h invented/widget.h" "$(sed -nE 's/^warning: (invented[^ ]+) is not installed: [0-9]+ to [0-9]+ left out.*/\1/p' absent/log | sort | paste -s -d ' ' -)"
note "$(grep '^warning: inv' absent/log | paste -s -d ' ' -)"
for x in 'ZzPointer.widget: left out, needs wdg_widget' 'ZzValue: left out' 'zz_red: left out' 'ZZ_CHOSEN: left out' 'zz_widget: left out, needs wdg_widget' 'ZzPacked: left out'; do grep -q "^$x" absent/report.txt || echo "$x"; done > silent
is "the report has each of them, with the reason" "" "$(cat silent)"
note "$(grep '^ZzValue: ' absent/report.txt)"
comm -23 <(defines built) a > gone
is "nothing else of Postgres is lost" "" "$(head -5 gone)"

# What an author sees who uses one.
mkdir -p author/src; echo 'Package { name: "author", src: "src", deps: [Dep { name: "pgsys", allow_ffi: true }] }' > author/package.blood
echo 'Workspace { members: ["author", "absent"] }' > workspace.blood
printf 'namespace author\npub fn f(p: std.ffi.MutPtr<pgsys.ZzPlain>) -> i32 needs { pgsys.Raw } fails { pgood.Error } { pgsys.zz_plain(p)? + pgsys.zz_red()? }\n' > author/src/a.blood
note "using zz_red: $(blood check author 2>&1 | grep -v zz_plain | grep -m1 rejected | cut -c1-200)"
rm -rf .blood

# ---- three real ones. As if the server had all three, whatever it really has.
printf '%s\n' pg_GSS_error pg_store_delegated_credential be_gssapi_read icu_from_uchar >> built/exports      # so that they are tried
OPTIONS="ENABLE_GSS HAVE_GSSAPI_GSSAPI_H USE_OPENSSL USE_ICU"
hide() { grep -rlE '#include <(gssapi|openssl|unicode)' "$1" | while read -r f; do sed -i.bak -E 's/#include <(gssapi|openssl|unicode)/#include <absent\/\1/' "$f"; rm -f "$f.bak"; done; }
MACROS=
PREPARE=; variant real $OPTIONS
PREPARE=hide; variant none $OPTIONS
note "all three absent: $(grep '^warning' none/log | paste -s -d ' ' -)"
note "left out: $(names_out none 'left out')"
note "installed here: $(for l in gssapi/gssapi openssl/ssl unicode/ucol; do grep -q "^$l.h: header not installed" real/report.txt || echo "${l%/*}"; done | paste -s -d ' ' -)"
defines none > n; defines real > r
grep -E '^(Port|Port\.(remote_host|gss)|pg_gssinfo|SSL_CTX)$' n | paste -s -d ' ' - > got
is "Port is bound without the field that needs GSSAPI" "Port Port.remote_host" "$(cat got)"
has "so is ClientAuthentication_hook" 'fn ClientAuthentication_hook\(' none/src/globals.blood
is "nothing is there that is not there with the libraries" "" "$(comm -23 n r | head -5)"
strip() { grep -hE '^(    fn |    @c_symbol|pub fn )' "$1"/src/{services,globals,calls,fields}.blood | sort; }
is "and what is there is the same" "" "$(comm -23 <(strip none) <(strip real) | head -5)"
comm -13 n r | grep -vE '\.' > back
note "installing them brings back: $(paste -s -d ' ' back)"
whole none
