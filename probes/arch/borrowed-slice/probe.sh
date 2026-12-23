# proves: A5b: Ptr<Lent> reads a pointer and length from C as a borrowed, bounds-checked slice with no copy
# needs: blood
# modes: dev release
blood_lib . l.a
must ${CC:-clang} -w main.c l.a -o m
is "reads C memory in place, with its length" "sum 198, empty 0, same address 1, last byte 67 trap 0, past the end trap 1" "$(./m)"
# control: were the layout not {pointer, length}, the probe would notice
sed 's/{ const void \*p; uint64_t n; }/{ uint64_t n; const void *p; }/' main.c > swapped.c
must ${CC:-clang} -w swapped.c l.a -o swapped
o=$(./swapped 2>&1); [ "$o" != "$(./m)" ] && ok "control: a different layout is noticed" || bad "control: a different layout is noticed" "$o"

# An extern service may not return the typed pointer: `check` accepts it, `build` does not.
sed -i.bak 's/fn slice_of(d: u64) -> u64/fn slice_of(d: u64) -> std.ffi.Ptr<Lent>/; s/std.ffi.Ptr.from_raw<Lent>(C.slice_of(t.d))/C.slice_of(t.d)/' src/vw.blood; rm src/*.bak
runs "check accepts an extern that returns Ptr<Lent>" blood check .
rejects "build refuses it" "unsupported effects" blood build . --emit staticlib "--$MODE" -o x.a
