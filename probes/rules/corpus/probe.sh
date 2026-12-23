# proves: RULES-W3, F9: the analyzer gives the known answer for each function of a small C server
# needs: blood
. "$PROBES/rules/common/analyzer.sh"
S=server/src
# The two libraries that a Postgres build makes of src/common and src/port.
for lib in common:quiet port:helper port:own_flag; do dir=${lib%%:*} name=${lib#*:}
  must ${CC:-clang} -w -DOWN_FLAG=2 -I$S/include -c -o ${name}_srv.o $S/$dir/$name.c; must ar rcs $S/$dir/libpg${dir}_srv.a ${name}_srv.o; done

analyzer server -o facts > summary; is "every file of the server was analyzed" 0 $?
while read -r f want; do is "$f: $want" "$want" "$(value facts $f throws)"; done < expected
has "a skipped fragment is explained" 'fragment.c","because":"analyzed as part of src/backend/other.c' facts
has "a program is explained" 'zic.c","because":"a separate program' facts
has "a file for Windows is explained" 'win32thing.c","because":"Windows only' facts
has "the unknown function is named" '^unknown functions: nobody_knows$' summary

is "raises" '[{level:ERROR,sqlstate:42809,message:negative: %d}]' "$(value facts throws_itself raises)"
is "asserts" '[x > 0]' "$(value facts quiet_assert asserts)"
is "NULL from itself" itself "$(value facts null_direct returns_null)"
is "NULL from a callee" null_direct "$(value facts null_passed_on returns_null)"
is "NULL that becomes an error" "" "$(value facts null_is_an_error returns_null)"
is "NULL that would have crashed" "" "$(value facts null_read_through returns_null)"
is "allocates" "always current" "$(value facts new_node allocates) $(value facts new_node context)"
is "allocates or NULL" "always itself" "$(value facts new_or_null allocates) $(value facts new_or_null returns_null)"
is "allocates or not" sometimes "$(value facts old_or_new allocates)"
is "keeps an argument in another" '[item in list]' "$(value facts keep_in keeps)"
is "keeps an argument in a global" '[item]' "$(value facts keep_global keeps)"
is "keeps an argument in a local" "" "$(value facts keep_local keeps)"
is "frees an argument" '[old]' "$(value facts free_it frees)"

# Make one static function throw. Only the function that calls it may change.
cp -R server planted
sed 's/^static int check(int x) {/& if (x == 77) ereport(ERROR, errmsg("planted"));/' $S/backend/throws.c > planted/src/backend/throws.c
analyzer planted -o planted.facts --why quiet_static > why
is "a planted throw is found in its caller" error "$(value planted.facts quiet_static throws)"
has "the way to it is shown" 'throws.c:[0-9]+: quiet_static calls check' why
is "control: nothing else changed" quiet_static "$(diff facts planted.facts | sed -nE 's/^> \{"function":"([a-z_]+)".*/\1/p' | tr '\n' ' ' | sed 's/ $//')"

# From the source alone: what is owned, what borrows from it, what may be missing. Then Blood refuses the misuse.
analyzer server --declarations declarations --claims claims --header thing.h --blood thing.blood > emitted
is "owned, and ended by" "owned [thing_close]" "$(value claims thing_open result) $(value claims thing_open release)"
is "never NULL" never "$(value claims thing_open null)"
is "owned through another function, or NULL" "owned maybe" "$(value claims thing_try_open result) $(value claims thing_try_open null)"
is "borrowed from its argument" "borrowed [t]" "$(value claims thing_size result) $(value claims thing_size from)"
mkdir -p module/src; echo 'Package { name: "pg", src: "src" }' > module/package.blood
module() { { cat thing.blood; echo "$1"; } > module/src/pg.blood; (cd module && blood check . 2>&1); }
T='needs { Transaction } fails { Error }'
runs "the module takes a correct program" module "pub fn w() $T { let t = Transaction.thing_open(1)?
  Transaction.thing_close(move t) }"
rejects "and refuses a leak" linear_not_consumed module "pub fn w() $T { let t = Transaction.thing_open(1)?
  let _ = Transaction.thing_size(t) }"
rejects "a use after the end" live_view module "pub fn w() -> int_pointer $T { let t = Transaction.thing_open(1)?
  let n = Transaction.thing_size(t)
  Transaction.thing_close(move t)
  n }"
rejects "and a result used untested" type_mismatch module "pub fn w() $T { let t = Transaction.thing_try_open(1)?
  Transaction.thing_close(move t) }"

# The analyzer must not be quiet about a hole.
cp -R server broken; echo 'int broken(void) { return nowhere; }' >> broken/src/backend/other.c
analyzer broken > broken.out; is "control: a file that does not compile fails the run" 1 $?
has "and is named" 'other.c: does not compile: use of undeclared identifier' broken.out
cp -R server flagless; sed '/OWN_FLAG/d' server/src/port/Makefile > flagless/src/port/Makefile
analyzer flagless > flagless.out; is "control: without its own option, a file that needs one fails the run" 1 $?
has "and it is that file" 'own_flag.c: does not compile' flagless.out
cp -R server unlisted; sed 's| src/backend/pointers.o||' server/src/backend/objfiles.txt > unlisted/src/backend/objfiles.txt
analyzer unlisted > unlisted.out; is "control: a file nobody can explain fails the run" 1 $?
has "and is named too" 'pointers.c: UNEXPLAINED' unlisted.out
rm unlisted/src/backend/objfiles.txt; rejects "a tree that was not built is refused" "has not been built" analyzer unlisted
runs "its own tests pass" sh -c "cd '$WORK/analyze' && blood test"
