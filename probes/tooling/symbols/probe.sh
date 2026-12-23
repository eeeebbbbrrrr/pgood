# proves: TOOLING-R7: with --symbols, an address inside the finished library resolves to a line of the .blood file; without it, to nothing
# needs: blood pg
# modes: dev release
shim wrap.o wrap.c
# where LIB NAME   file and line of the function whose symbol contains NAME
where() { local a; a=0x$(nm "$1" | awk -v n="$2" 'index($3, n) && !index($3, ".cold") {print $1; exit}')
  if [ "$OS" = darwin ]; then rm -rf "$1.dSYM"; dsymutil "$1" -o "$1.dSYM" 2>/dev/null; atos -o "$1.dSYM/Contents/Resources/DWARF/$(basename "$1")" "$a"
  else $(command -v llvm-symbolizer || echo addr2line) -e "$1" "$a"; fi; }
build() { blood_lib tiny "$1.a" $2; EXPORTS="Pg_magic_func pg_finfo_tiny tiny" link_so "$1.so" wrap.o "$1.a"; }
build with --symbols; build without
# A function begins at its attributes, one line above `fn` here.
fn=$(grep -n 'fn inner' src/tiny.blood | cut -d: -f1)
where with.so tiny.inner > got; has "a function that is not exported resolves to its lines" "tiny\.blood:($((fn - 1))|$fn)" got
where without.so tiny.inner > got; lacks "control: no line without --symbols" "tiny\.blood" got
printf '%s\n' Pg_magic_func pg_finfo_tiny tiny | sort > want; exported with.so | sed 's/^_//' > got; same "line tables add no exports" want got
note "with: $(($(wc -c < with.so) / 1024)) kB, without: $(($(wc -c < without.so) / 1024)) kB"
pg_up; sql -c "create function tiny(int) returns int as '$PWD/with.so' language c" > out
is "it runs" 43 "$(sql -c 'select tiny(21)')"
sql -c 'select tiny(5000)' > out; has "a trap needs no symbols to name its line" "assertion_failed in tiny:tiny.inner at src/tiny.blood:$((fn + 1))" out; no_crash
