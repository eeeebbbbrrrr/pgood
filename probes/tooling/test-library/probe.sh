# proves: TOOLING-R9, TOOLING-R10: test files can be part of a library build, plain assert is contained there, and property tests shrink; a check that shows its values ends the process
# needs: blood
# modes: dev release
. "$PROBES/tooling/common/blood-src.sh"; take verify
blood_lib glue glue.a; must ${CC:-clang} main.c glue.a -o main $([ "$OS" = linux ] && echo "-lm -lpthread -ldl")
runs "the same file still runs under blood test" blood test ext
call() { ./main "$@" > out 2>&1; echo $?; }

is "a test that holds" 0 "$(call plain 2)"; has "returns" "still running" out; lacks "without a trap" trapped out
line=$(grep -n 'fn server_test' ext/src/ext_tests.blood | cut -d: -f1)
is "a plain assert that fails" 0 "$(call plain 3)"; has "is a trap with file and line" "trapped: .*assertion_failed.*ext/src/ext_tests.blood:$line" out; has "and the process goes on" "still running" out

# std.test.Asserts knows both values, but in a library it prints them and exits. A layer of our own is never asked.
for how in recorded ours; do
  is "$how: a check through std.test.Asserts ends the process" 1 "$(call $how 3)"; has "$how: after printing both values" "6 != 4" out; lacks "$how: no layer of ours is called" "our layer|still running" out
done

is "a property that holds" 0 "$(call property 0)"; has "is reported" "holds: 1" out
is "control: a property with one planted bug" 0 "$(call property 1)"; has "is found and shrunk to the exact value" "failed at trial .*draws \[0, 77\]" out; has "with a token to replay it" "replay bt1_" out; has "and the process goes on" "still running" out

sed 's/, batches: .*]//' ext/package.blood > p; mv p ext/package.blood
rejects "control: without batches, a test file is not in the library" unbound_name blood build glue --emit staticlib "--$MODE" -o none.a
