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
T='needs { Transaction, Backend } fails { Error }'
runs "the module takes a correct program" module "pub fn w() $T { let t = Transaction.thing_open(1)?
  Transaction.thing_close(move t) }"
rejects "and refuses a leak" linear_not_consumed module "pub fn w() $T { let t = Transaction.thing_open(1)?
  let _ = Backend.thing_size(t) }"
rejects "a use after the end" live_view module "pub fn w(a: Thing) -> view int_pointer from { a } $T { let t = Transaction.thing_open(1)?
  let n = Backend.thing_size(t)
  Transaction.thing_close(move t)
  n }"
rejects "and a result used untested" type_mismatch module "pub fn w() $T { let t = Transaction.thing_try_open(1)?
  Transaction.thing_close(move t) }"

# Rules that only habits of callers show, in habits.c.
params() { fact claims "$1" | sed -E 's/.*"params":\[(.*)\].*/\1/' | grep -oE "\"$2\":\"[^\"]*\"" | sed 's/^[^:]*://' | tr -d '"'; }   # params FUNCTION KEY
is "a constant switches a lock on and off" "[box,mode,0 BOX_UNLOCK,1 BOX_SHARE,2 BOX_EXCLUSIVE]" "$(value claims box_lock switches)"
is "a change needs the lock, exclusively" "box_lock 2 BOX_EXCLUSIVE" "$(params box_change needs)"
is "a look needs it shared" "box_lock 1 BOX_SHARE" "$(params box_look needs)"
is "control: giving the box back needs no lock" "" "$(params box_give needs)"
is "an insert needs a relation opened with enough" "LOCKMODE 3 RowExclusiveLock" "$(params rel_insert needs)"
is "control: a count is content with any mode" "" "$(params rel_count needs)"
is "an output says something only after a yes" output "$(params find_size filled)"
is "a call through a table that handlers fill in" "borrowed [from]" "$(value claims begin_any result) $(value claims begin_any from)"
is "a call through a constant table" allocated "$(value claims make_any result)"
sed 's/, &n)) box_change(n); }$/, \&n)) box_change(n); else box_change(n); }/' $S/backend/habits.c > habits.c; cp -R server careless; cp habits.c careless/src/backend/habits.c
analyzer careless --declarations declarations --claims careless.claims > careless.out
is "control: if callers look after a no, nothing is claimed" "" "$(fact careless.claims find_size | grep -o '"filled"')"

# A struct passed by value arrives as one argument, two or an address, by processor. The answers may not depend on it.
cat > x86 <<'X'
#!/bin/sh
case $(uname) in Darwin) t=x86_64-apple-macos11 ;; *) t=x86_64-linux-gnu ;; esac
exec ${CC:-clang} --target=$t "$@" -idirafter /usr/include/$(uname -m)-linux-gnu
X
chmod +x x86; ./x86 -S -emit-llvm -O1 -fno-discard-value-names -I$S/include -o structs.ll $S/backend/structs.c
has "control: x86-64 passes a struct in two parts" 'key_read\(i64 %key.coerce0, i32 %key.coerce1' structs.ll
analyzer server --clang "$PWD/x86" --declarations declarations --claims x86.claims > x86.out
is "x86-64 gives the same claims" "" "$(diff claims x86.claims)"
all_params() { fact claims "$1" | grep -oE '"name":"[^"]*"|"null":"[^"]*"|"written":"[^"]*"' | sed 's/^"\([a-z]\)[a-z]*":"\(.*\)"/\2/' | tr '\n' ' '; }
is "a pointer after a struct" "key out never written " "$(all_params key_read)"
is "a pointer before one that keeps it" "[to]" "$(fact claims key_put | grep -oE '"kept":\[[^]]*' | sed 's/.*://' | tr -d '"')]"
is "a result that points into what follows a struct" "borrowed [list]" "$(value claims key_pick result) $(value claims key_pick from)"
is "a struct returned through an address is no argument" "from never n " "$(all_params wide_make)"
is "NULL given after a struct" "wide more maybe " "$(all_params wide_sum)"
is "a struct handed on through a table" "borrowed [list]" "$(value claims pick_any result) $(value claims pick_any from)"

is "a struct whose pointer is kept in the result" "[result]" "$(fact claims node_make | grep -oE '"kept":\[[^]]*' | sed 's/.*://' | tr -d '"')]"
is "a struct in memory that holds pointers is open" "[what becomes of the pointers in crate, if it has any]" "$(value claims node_note open)"
is "control: a struct of numbers alone is not" "" "$(value claims wide_make open)$(value claims wide_sum open)"
is "a result that holds pointers is open" "[where the pointers in its Pair come from, if it has any]" "$(value claims pair_of open)"

has "control: x86-64 returns a pointer inside a struct" 'define .*\{ i8, ptr \} @tagged_of' structs.ll
is "a struct that holds a new pointer is not a new pointer" "open open" "$(value claims tagged_of result) $(value x86.claims tagged_of result)"
is "an atomic store writes" "latch never written " "$(all_params latch_open)"
is "an atomic exchange reads and writes" "latch never read and written " "$(all_params latch_take)"
is "control: a volatile read does not write" "latch never " "$(all_params latch_look)"

is "control: what is only filled by asking must have been filled" "object filled" "$(fact claims jar_try | grep -oE '"filled":"[^"]*' | sed 's/.*"//') $(fact claims jar_pour | grep -oE '"filled":"[^"]*' | sed 's/.*"//')"
is "a lock that is mostly taken without asking need not have been" " " "$(fact claims bolt_try | grep -oE '"filled":"[^"]*' | sed 's/.*"//') $(fact claims bolt_draw | grep -oE '"filled":"[^"]*' | sed 's/.*"//')"

# What Postgres guarantees its callbacks, in callbacks.c.
analyzer server --declarations declarations --callbacks callbacks --check > callbacks.log
callback() { grep "^{\"callback\":\"$1\"," callbacks | sed -nE "s/.*\"$2\":\"([^\"]*)\".*/\1/p"; }   # callback NAME KEY (its last one)
of() { grep "^{\"callback\":\"$1\"," callbacks | grep -oE "\"$2\":\"[^\"]*" | head -1 | sed 's/.*"//'; }  # of NAME KEY (its first one)
is "a hook, and what runs without it" "hook standard_grow" "$(of grow_hook kind) $(of grow_hook default)"
is "NULL that is passed, and a pointer that was read through" "never maybe" "$(grep '^{"callback":"grow_hook"' callbacks | grep -oE '"null":"[a-z]*' | sed 's/.*"//' | tr '\n' ' ' | sed 's/ $//')"
is "whether the one before it must run is open" 1 "$(grep '^{"callback":"grow_hook"' callbacks | grep -c 'whether the hook that was there before')"
is "a member that is called unasked, one that is asked for, one that is missed with an error" "required optional error" "$(of Forester.plant needed) $(of Forester.prune needed) $(of Forester.measure needed)"
is "a result that is read through untested is never NULL" never "$(callback Forester.plant null)"
is "a function handed on through a table is called" "1 required" "$(grep '^{"callback":"tree_walk(visit)"' callbacks | grep -oE '"calls":[0-9]*' | sed 's/.*://') $(of 'tree_walk(visit)' needed)"
is "and gets a pointer that is gone after the call" proved "$(of 'tree_walk(visit)' call_only)"
has "core keeps to all of it" '^0 of [0-9]+ facts about callbacks are broken' callbacks.log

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
