# proves: TOOLING-R5, T6: a program can link Blood's own parser and read every @pg.* annotation with its exact bytes; gates on statements, match arms and `namespace` are refused, so they must go before parsing
# needs: blood
. "$PROBES/tooling/common/blood-src.sh"
# A workspace member must be a real directory. The copy shares blocks with the original where the filesystem can.
copy() { if [ "$OS" = darwin ]; then cp -Rc "$1" "$2" 2>/dev/null || { rm -rf "$2"; cp -R "$1" "$2"; }; else cp -R --reflink=auto "$1" "$2"; fi; }
must copy "$BLOOD_SRC/compiler" compiler; mkdir pkg; for p in verify diff binfmt core; do must copy "$BLOOD_SRC/pkg/$p" "pkg/$p"; done
must blood build reader.main --release -o reader.out
note "reader: $(($(wc -c < reader.out) / 1024)) kB; its Blood store: $(du -sm .blood | cut -f1) MB"

./reader.out annotated.blood > got; is "every annotated item parses" 0 $?
cat > want <<'T'
5 items in x
operation @pg.guc(name: "x.é", default: 1) [name default]
item @pg.type(name: "s", like: "float8") [name like]
field @pg.only(min: 17) [min]
variant @pg.only(max: 16) [max]
item @pg.fn(name: "n", cost: 10, immutable, returns_table: "a, b") [name cost _ returns_table]
parameter @pg.default("1") [_]
item @pg.test(error: "x") [error]
T
same "each annotation comes back byte for byte, with its keys" want got

# try LABEL LINE   reads a file from standard input; "GATE" stands for the annotation, which is refused at LINE
try() { sed 's/GATE/@pg.only(min: 17)/' > with.blood; sed 's/@pg.only(min: 17)//' with.blood > without.blood
  is "a gate on $1 is refused" "refused at line $2" "$(./reader.out with.blood)"; runs "control: the same file parses without it" ./reader.out without.blood; }
printf 'namespace x\nfn f(a: i32) -> i32 {\n  GATE let b = 3\n  b\n}\n' | try "a statement" 3
printf 'namespace x\nfn f(a: i32) -> i32 { match a {\n  GATE 1 => 2\n  _ => a\n} }\n' | try "a match arm" 3
printf 'GATE namespace x\nfn g() {}\n' | try "namespace" 1

mkdir -p solo/src; echo 'Package { name: "solo", src: "src" }' > solo/package.blood; cp annotated.blood solo/src/x.blood
(cd solo && blood check > ../check.out 2>&1); is "control: the compiler itself refuses annotated source" 1 $?; has "because it does not know the attribute" "pg\.(type|only|fn|guc)" check.out
