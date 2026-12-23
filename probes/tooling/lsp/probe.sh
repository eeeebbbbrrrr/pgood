# proves: TOOLING-R4, A12: `blood lsp` serves unsaved text in a generated workspace, at exact positions; it has hover and definition but no completion
# needs: blood
(cd client && must blood build client.main --release -o ../lsp-client)
root=$(cd ws && pwd -P); before=$(cksum < ws/geo/src/geo.blood)
./lsp-client "$root" geo/src/geo.blood > got 2> err || bad "the session ran" "$(cat err)"
cat > want <<'T'
sync full
broken 1 unbound_name 6:20
after-unicode 1 unbound_name 5:41
fixed 0
hover shows the runtime's doc comment
definition is in the runtime
completion method not found
T
same "diagnostics, hover, definition and completion" want got
# Line 5 holds an accented letter and a character outside the BMP before the error: 41 in UTF-16 units, 44 in bytes, 40 in characters.
is "the file on disk was not touched" "$before" "$(cksum < ws/geo/src/geo.blood)"
is "control: the workspace itself is clean" 0 "$(cd ws && blood check > ../check.out 2>&1; echo $?)"
sed 's/dy \* dy/dy * nope/' ws/geo/src/geo.blood > n; mv n ws/geo/src/geo.blood
(cd ws && blood check > ../check.out 2>&1); has "control: blood check puts the same error at the same place, counted from 1" "geo/src/geo.blood:7:21" check.out
(cd ws && blood --json check > ../check.json 2>/dev/null); has "blood --json check has rendered text only" '"diagnostics":\["' check.json
note "$(cat err)"
