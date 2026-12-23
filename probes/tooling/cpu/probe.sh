# proves: TOOLING-P5: BLOOD_CPU=generic removes every instruction newer than baseline x86-64 from a static library, std included; Blood's default does not
# needs: blood
# Builds for x86-64 Linux on any machine, so it disassembles and does not run the result.
dir=${BLOOD_LLVM_BIN:-}; command -v "${dir:+$dir/}llvm-ar" > /dev/null || skip "no llvm-ar, which Blood needs to build for another system"
dis=$(command -v llvm-objdump || command -v objdump)
# new ARCHIVE   its AVX and BMI instructions. `tzcnt` is left out: an older CPU runs it as `bsf`, and compilers rely on that.
new() { rm -rf o; mkdir o; (cd o && ar x "../$1" && for f in *; do "$dis" -d --no-show-raw-insn "$f"; done) > "$1.s" 2>/dev/null
  awk -F'\t' '{print $2}' "$1.s" | awk '{print $1}' | grep -E '^(v[a-z]+[a-z0-9]*|andn|mulx|pdep|pext|rorx|sarx|shlx|shrx|bzhi|bls(r|i|msk)|bextr|lzcnt|movbe|popcnt)[lqwb]?$' | grep -v '^verr\|^verw' | sort | uniq -c | sort -rn; }
target=x86_64-linux-gnu
must blood build tiny --emit staticlib --release --target $target -o default.a
BLOOD_CPU=generic must blood build tiny --emit staticlib --release --target $target -o generic.a
new generic.a > generic; new default.a > default
is "the disassembly is of x86-64" yes "$(grep -q '%r[a-z0-9]*' generic.a.s && echo yes)"
is "generic: none" "" "$(cat generic)"
[ -s default ] && ok "control: the default has them" || bad "control: the default has them"
note "default: $(awk '{n += $1} END {print n}' default) instructions, most often $(head -4 default | awk '{printf "%s ", $2}')"
note "generic.a is $(($(wc -c < generic.a) / 1024)) kB, default.a $(($(wc -c < default.a) / 1024)) kB"
rejects "an installed Blood cannot rebuild std: with BLOOD_STD_STORE=0 it has none" unbound_name env BLOOD_STD_STORE=0 blood build tiny --emit staticlib --release -o none.a
