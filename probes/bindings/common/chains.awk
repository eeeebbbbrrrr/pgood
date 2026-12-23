# awk -v part=header|rules|memory|blood -f chains.awk chains   for each hook, the call of the rest of the chain.
# Stands in for what 07 section 5.4 generates from the hook typedefs. A line is: HOOK | FUNCTION WITHOUT ONE | PARAMETERS
BEGIN { FS = " *[|] *"
  if (part == "blood") print "namespace rt\npub extern service Previous {" }
{ n = split($3, p, /, */); args = ""
  for (i = 1; i <= n; i++) { a = p[i]; sub(/.*[ *]/, "", a); args = args (i > 1 ? ", " : "") a }
  prev = "pgood_prev_" $1; otherwise = $2 ? $2 "(" args ")" : "(void) 0"
  if (part == "header") printf "extern %s_hook_type %s;\n#define chain_%s(%s) (%s ? %s(%s) : %s)\n", $1, prev, $1, args, prev, prev, args, otherwise
  if (part == "rules") printf "macro void chain_%s(%s)\n", $1, $3
  if (part == "memory") printf "%s_hook_type %s;\n", $1, prev
  if (part == "blood") printf "    @c_symbol(\"%s\") fn %s() -> std.ffi.MutPtr<u64>;\n", prev, $1 }
END { if (part == "blood") print "}" }
