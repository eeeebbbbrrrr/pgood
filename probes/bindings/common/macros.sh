# Sorts the macros of the server headers by what they are, by asking clang. Needs FLAGS and INC.
# Each question is one file with one macro on each line; the lines clang complains about are the "no"s.

# clang_accepts UMBRELLA FORMAT < names > names that compile. In FORMAT, @ is the macro and # its number.
clang_accepts() { local t; t=$(mktemp -d "$WORK/ask.XXXXXX"); cat > "$t/names"
  { echo "#include \"$1\""; echo '#line 1 "ask"'; awk -v f="$2" '{ s = f; gsub(/@/, $1, s); gsub(/#/, NR, s); print s }' "$t/names"; } > "$t/ask.c"
  clang $FLAGS -fsyntax-only -ferror-limit=0 -fno-caret-diagnostics "$t/ask.c" 2>&1 | sed -nE 's/^ask:([0-9]+):[0-9]+: (fatal )?error.*/\1/p' | sort -un > "$t/no"
  awk -v file="$t/no" 'BEGIN { while ((getline line < file) > 0) no[line] } !(NR in no)' "$t/names"; rm -rf "$t"; }

# _Generic is what turns strings away: clang folds !!"text" to a constant.
INTEGER='enum { e_# = _Generic((@), _Bool:1, char:1, signed char:1, unsigned char:1, short:1, unsigned short:1, int:1, unsigned:1, long:1, unsigned long:1, long long:1, unsigned long long:1) + 0*!!(@) };'

# sort_macros UMBRELLA DIR   writes DIR/{objects,functions,empty,statements,strings,integers,constants,runtime}
sort_macros() { local d=$2; mkdir -p "$d"
  # Macros still defined at the end, and only those from server headers.
  clang $FLAGS -E -dD "$1" | awk -v inc="$INC/" '
    /^# [0-9]+ "/ { split($0, q, "\""); ours = index(q[2], inc) == 1; next }
    /^#define /   { n = $2; sub(/\(.*/, "", n); kind[n] = !ours ? "" : ($2 ~ /\(/) ? "functions" : (NF > 2) ? "objects" : "empty"; next }
    /^#undef /    { delete kind[$2] }
    END           { for (n in kind) if (kind[n] != "") print kind[n], n }' | sort > "$d/all"
  for k in functions objects empty; do awk -v k=$k '$1 == k { print $2 }' "$d/all" > "$d/$k"; done
  clang_accepts "$1" 'static inline void f_#(void) { (void)(@); }' < "$d/objects" > "$d/expressions"
  comm -23 "$d/objects" "$d/expressions" > "$d/statements"
  clang_accepts "$1" 'static const char s_#[] = "" @;' < "$d/expressions" > "$d/strings"
  comm -23 "$d/expressions" "$d/strings" > "$d/rest"
  clang_accepts "$1" "$INTEGER" < "$d/rest" > "$d/integers"
  comm -23 "$d/rest" "$d/integers" > "$d/rest2"
  clang_accepts "$1" 'static const __typeof__(@) v_# = @;' < "$d/rest2" > "$d/constants"
  comm -23 "$d/rest2" "$d/constants" > "$d/runtime"; }
