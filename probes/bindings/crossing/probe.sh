# proves: bindings 4, B3: null typed pointers trap when they cross to or from C; u64, Option and plain records do not
# needs: blood
# modes: dev release
for d in works traps refused; do cp c.c $d; done
(cd works && runs "addresses, options, records, globals and chars cross" blood test "--$MODE")
(cd traps && for t in "null argument" "null function argument" "still null after the call" "null result"; do
  rejects "a typed pointer traps: $t" "assertion_failed" blood test "--$MODE" -k "$t"; done)
(cd refused && rejects "a mut record that holds a pointer does not build" "unsupported effects" blood test "--$MODE")
