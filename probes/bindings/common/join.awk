# Joins the two generators: the analyzer's Blood module, in which a callback is a service that an author's layer fulfills,
# and bindgen's `pgsys`, which knows addresses. Stands in for what 07 sections 5.4 and 5.5 generate. No name of Postgres is in this file.
#
#   awk -v part=PART -f join.awk CLAIMS MODULE [PGSYS SOURCES]
#
#   rules, header   for bindgen: a macro for each hook that calls through its saved pointer
#   module          MODULE, with the runtime's error in place of the stand-in, and with -v own=BUNDLE what the author needs besides
#   blood           namespace pg: handles from addresses, a layer for each service over pgsys, entries, installation
#   c               the entry points that Postgres calls
# What cannot be joined is an error on stderr, or `// NOT JOINED` above an operation that fails when it is called.
function die(what) { print "join: " what > "/dev/stderr"; failed = 1; exit 1 }
function trim(s) { gsub(/^ +| +$/, "", s); return s }
# Splits at the commas that are not inside brackets.
function pieces(s, out,   i, c, depth, n, from) {
  s = trim(s); if (s == "" || s == "void") return 0
  n = 0; from = 1; depth = 0
  for (i = 1; i <= length(s); i++) { c = substr(s, i, 1)
    if (index("(<{[", c)) depth++
    else if (index(")>}]", c)) depth--
    else if (c == "," && !depth) { out[++n] = trim(substr(s, from, i - from)); from = i + 1 } }
  out[++n] = trim(substr(s, from)); return n
}
# Where the bracket that opens at `at` closes.
function closing(s, at,   i, c, depth) {
  for (i = at; i <= length(s); i++) { c = substr(s, i, 1); if (c == "(") depth++; if (c == ")" && !--depth) return i }
  die("unbalanced: " s)
}
# Reads `NAME(PARAMS) -> RESULT from { LENDERS } .. fails` into the globals NAME, PARAMS, RESULT, LENDERS and FAILS.
function signature(s,   open, close_, rest) {
  open = index(s, "("); close_ = closing(s, open)
  NAME = substr(s, 1, open - 1); sub(/<.*/, "", NAME); PARAMS = substr(s, open + 1, close_ - open - 1); rest = substr(s, close_ + 1)
  FAILS = rest ~ / fails \{/; RESULT = LENDERS = ""
  if (match(rest, / from \{[^}]*\}/)) LENDERS = trim(substr(rest, RSTART + 7, RLENGTH - 8))
  if (rest ~ /^ -> /) { RESULT = substr(rest, 5); sub(/ (from|needs|fails) \{.*/, "", RESULT); sub(/;.*/, "", RESULT); sub(/ \{.*/, "", RESULT); RESULT = trim(RESULT) }
}
# One parameter into HOW ("mut", "move" or ""), PNAME and TYPE.
function parameter(s) { HOW = ""; if (s ~ /^(mut|move) /) { HOW = s; sub(/ .*/, "", HOW); sub(/^[a-z]+ /, "", s) }
  PNAME = s; sub(/:.*/, "", PNAME); TYPE = trim(substr(s, length(PNAME) + 2)) }
function text_of(line, key,   s) { if (!match(line, "\"" key "\":\"[^\"]*\"")) return ""; s = substr(line, RSTART, RLENGTH); sub(/^"[^"]*":"/, "", s); sub(/"$/, "", s); return s }

# What crosses for a type of the module: a number as itself, an address as 64 bits.
function wire(t) { if (t ~ /^([iuf][0-9]+|bool)$/) return t; return kind[t] == "value" ? "i64" : "u64" }
function c_wire(w) { if (w == "bool") return w; if (w == "f64") return "double"; if (w == "f32") return "float"; sub(/^i/, "int", w); sub(/^u/, "uint", w); return w }
function bare(t) { sub(/^Option</, "", t); sub(/>$/, "", t); sub(/^view /, "", t); return t }
function zero(w) { return w == "bool" ? "false" : w ~ /^f/ ? "0.0" : "0" w }
# A handle for the address `a`.
function make(t, a) { return t " { p: " a (leased[t] ? ", lease: at" : "") " }" }
function unmake(t, e) { return "let " t " { .. } = move " e }
function address(t, e) {
  if (t ~ /^Option</) return "(match " e " { .Some(x) => " address(bare(t), "x") ", .None => 0u64 })"
  t = bare(t)
  if (kind[t] == "handle") return e ".p"
  if (kind[t] == "wrap") return e "." field[t] ".p"
  return ""
}
# `e`, of the module's type `t`, as pgsys' type `p`; "" if there is no way.
function lower(t, e, p,   a) {
  if (t == p && !kind[t]) return e
  if (p ~ /^std\.ffi\./) { a = t == "u64" ? e : address(t, e); if (a == "") return ""; sub(/<.*/, "", p); return p ".from_raw(" a ")" }
  if (kind[t] == "value" && p ~ /^[iu][0-9]+$/) return e ".v" (p == "i64" ? "" : ".to_" p "()")
  if (newtype[p] && kind[t] == "value") return "pgsys." p " { v: " e ".v" (newtype[p] == "i64" ? "" : ".to_" newtype[p] "()") " }"
  if (newtype[p] == t) return "pgsys." p " { v: " e " }"
  return ""
}
# The other way, for a result of pgsys' type `p`, borrowed from `from`.
function raise(p, e, t, from,   b) {
  if (t == p && !kind[t]) return e
  if (newtype[p] == t) return e ".v"
  if (kind[t] == "value" && p ~ /^[iu][0-9]+$/) return t " { v: " e (p == "i64" ? "" : ".to_i64()") " }"
  if (kind[t] == "value" && newtype[p]) return t " { v: " e ".v" (newtype[p] == "i64" ? "" : ".to_i64()") " }"
  if (p !~ /^std\.ffi\./) return ""
  b = bare(t); if (from == "") return ""
  if (t ~ /^Option<view /) return "{ let r_ = " e ".raw(); if r_ == 0 { .None } else { .Some(lend<" lender_type(from) ", " b ">(" from ", " home(from) ", r_)?) } }"
  if (t ~ /^view /) return "lend<" lender_type(from) ", " b ">(" from ", " home(from) ", " e ".raw())?"
  if (kind[t] == "wrap" && inner[t] ~ /^view /) return t " { " field[t] ": lend<" lender_type(from) ", " bare(inner[t]) ">(" from ", " home(from) ", " e ".raw())? }"
  if (kind[t] == "wrap") return t " { " field[t] ": " inner[t] " { p: " e ".raw() }" (leased[t] ? ", lease: anchor<" lender_type(from) ">(" from ")" : "") " }"
  return ""
}
# Blood has methods only on types whose names begin with a capital letter.
function method(t, what) { return t ~ /^[A-Z]/ ? t "." what : what "_" t }
function lender_type(from) { return bare(type_of[from]) }
# Where the word goes that a `view` of a handle points to: with the lender if that is a context.
function home(from) { return lender_type(from) == "Context" ? from ".p" : "current()" }

/^\{"callback":/ { k = text_of($0, "callback"); id = k; gsub(/[(.]/, "_", id); gsub(/\)/, "", id); claim[id] = $0; callback[id] = k; next }
/^namespace / { ns = $2; if (part == "module" && ns == "pg") print; next }
ns == "pg" && part == "module" {
  if (/^pub struct Error /) next
  gsub(/fails \{ Error \}/, "fails { pgood.Error }"); gsub(/_with_[a-z_]+\./, "_with_")
  if (own && /^pub fn [A-Za-z_0-9]+_entry\(/) sub(/ needs \{ /, "&std.Unsafe, " own ", ")
  print
}
ns == "pg" && /^(@derive\(Copy\) )?pub (linear )?struct / {
  t = $0; sub(/.*struct /, "", t); body = t; sub(/ .*/, "", t); leased[t] = body ~ /lease: view Anchor/
  if (body ~ /\{ pub v: i64 \}/) kind[t] = "value"
  else if (body ~ /\{ priv p: u64/) { kind[t] = "handle"; handles[++nhandles] = t }
  else if (match(body, /\{ (pub|priv) [a-z]+: (view )?[A-Za-z_]+/)) { kind[t] = "wrap"; s = substr(body, RSTART + 2, RLENGTH - 2); sub(/^[a-z]+ /, "", s); field[t] = s; sub(/:.*/, "", field[t]); inner[t] = trim(substr(s, length(field[t]) + 2)) }
}
ns == "pg" && /^pub service / { service = $3; services[++nservices] = service; next }
ns == "pg" && /^}/ { service = "" }
ns == "pg" && service && / so it gets NULL there/ { t = $0; sub(/, so it gets NULL there.*/, "", t); sub(/.* /, "", t); null_for = null_for " " t " " }
ns == "pg" && service && /^    fn / { s = substr($0, 8); sub(/\(.*/, "", s); nulls[s] = null_for; null_for = ""; ops[service, ++nops[service]] = substr($0, 8) }
ns == "pg" && /^pub fn [A-Za-z_0-9]+_entry\(/ { entries[++nentries] = substr($0, 8) }
ns == "pgsys" && /^pub fn [A-Za-z_0-9]+\(/ { s = substr($0, 8); signature(s); if (!(NAME in below)) below[NAME] = s }
ns == "pgsys" && /pub struct [A-Za-z_0-9]+ \{ pub v: [iu][0-9]+ \}/ { t = $0; sub(/.*pub struct /, "", t); w = t; sub(/ .*/, "", t); sub(/.*pub v: /, "", w); sub(/ .*/, "", w); newtype[t] = w }

# The C side of a callback: CRESULT, CTYPES[], CNAMES[]; NC of them.
function c_side(id,   c, open, s, i) {
  if (!(id in claim)) die("no claim for " id)
  c = text_of(claim[id], "c_type"); open = index(c, "("); CRESULT = trim(substr(c, 1, open - 1)); NC = pieces(substr(c, open + 1, length(c) - open - 1), CTYPES)
  s = claim[id]; sub(/.*"params":\[/, "", s); for (i = 1; i <= NC; i++) { CNAMES[i] = text_of(s, "name"); if (CNAMES[i] == "") CNAMES[i] = "argument_" (i - 1); s = substr(s, index(s, "}") + 1) }
  KIND = text_of(claim[id], "kind"); DEFAULT = text_of(claim[id], "default"); MAY = text_of(claim[id], "error") == "may"
}
function entry_id(e) { signature(e); sub(/_entry$/, "", NAME); return NAME }

END {
  if (failed) exit 1
  if (part == "rules" || part == "header") for (e = 1; e <= nentries; e++) { id = entry_id(entries[e]); c_side(id); if (KIND != "hook") continue
    a = b = ""; for (i = 1; i <= NC; i++) { a = a ", " CTYPES[i] (CTYPES[i] ~ /\*$/ ? "" : " ") "a" i; b = b ", a" i }
    if (part == "rules") print "macro " CRESULT (CRESULT ~ /\*$/ ? "" : " ") "call_" id "(void *f" a ")"
    else print "#define call_" id "(f" b ") ((__typeof__(" callback[id] ")) (f))(" substr(b, 3) ")" }
  if (part == "blood") emit_blood()
  if (part == "c") emit_c()
}
# The parameters of an entry, in the order of C, into WIRE[], and what the module calls each.
function order(id, e,   n, p, i, by) {
  c_side(id); signature(e); n = pieces(PARAMS, p); split("", by); for (i = 1; i <= n; i++) { parameter(p[i]); by[PNAME] = p[i] }
  NOUT = 0; for (i = 1; i <= NC; i++) if (CNAMES[i] in by) { parameter(by[CNAMES[i]]); WIRE[i] = kind[TYPE] || TYPE ~ /^(Option|view)/ || TYPE ~ /^([iuf][0-9]+|bool)$/ ? wire(TYPE) : "u64" } else { OUTS[++NOUT] = i; WIRE[i] = "u64" }
}
function answer(id,   t) {      # what the entry gives back to C, as it crosses
  if (CRESULT == "void") return ""
  t = RESULT; if (t ~ /^\(/) { t = substr(t, 2, length(t) - 2); sub(/, .*/, "", t) }
  return wire(t)
}
function emit_c(   e, id, i, types, named, given, w, call) {
  for (e = 1; e <= nentries; e++) { id = entry_id(entries[e]); order(id, entries[e]); types = named = given = ""
    for (i = 1; i <= NC; i++) { types = types ", " c_wire(WIRE[i]); named = named ", " CTYPES[i] (CTYPES[i] ~ /\*$/ ? "" : " ") "a" i; given = given ", (" c_wire(WIRE[i]) ") a" i }
    w = answer(id); call = "joined_" id "(" substr(given, 3) ")"
    printf "\nextern %s joined_%s(%s);\nextern %s entry_%s(%s);\n%s\nentry_%s(%s)\n{\n", (w == "" ? "void" : c_wire(w)), id, substr(types, 3), CRESULT, id, substr(named, 3), CRESULT, id, substr(named, 3)
    if (w != "") { print "\t" c_wire(w) "\t\tret = 0;\n"; call = "ret = " call }
    print "\t" (MAY ? "PGOOD_ENTER(" call ", pgood_raise)" : "PGOOD_CALLBACK(" call ")") ";" (w == "" ? "" : "\n\treturn (" CRESULT ") ret;") "\n}"
    # The compiler holds the entry against the type that the header gives the pointer.
    if (KIND == "hook") printf "static __typeof__(%s) const check_%s __attribute__((unused)) = entry_%s;\n", callback[id], id, id
    if (KIND == "member") { i = index(callback[id], "."); printf "static __typeof__(((%s *) 0)->%s) const check_%s __attribute__((unused)) = entry_%s;\n", substr(callback[id], 1, i - 1), substr(callback[id], i + 1), id, id }
    if (KIND == "hook") print "uint64 pgood_before_" id ";" }
}
function emit_blood(   e, i, s, id, t) {
  print "// Made by join.awk; do not edit.\nnamespace pg\n"
  print "pub extern service Entries {"
  for (e = 1; e <= nentries; e++) { id = entry_id(entries[e]); c_side(id); print "    @c_symbol(\"entry_" id "\") fn " id "() -> std.ffi.MutPtr<()>;"
    if (KIND == "hook") { print "    @c_symbol(\"pgood_before_" id "\") fn before_" id "() -> std.ffi.MutPtr<u64>;"; if (DEFAULT) print "    @c_symbol(\"" DEFAULT "\") fn default_" id "() -> std.ffi.MutPtr<()>;" } }
  print "}\npub bundle Below = { rt.Pg, Entries }"
  print "@derive(Copy) @repr(C) struct Lent<T> { v: view T }"
  print "@derive(Copy) @repr(C) struct Span { p: u64, n: u64 }"
  print "fn slot() -> u64 needs { std.Unsafe, rt.Pg } { pgood.Core.slot().raw() }"
  print "fn at_address<L: ?Discard, T: ?Discard>(at: L, p: u64) -> view T from { at } needs { std.Unsafe, rt.Pg } {\n    std.ffi.MutPtr.from_raw<Span>(slot()).write(Span { p, n: 1 })\n    std.ffi.Ptr.from_raw<Lent<T>>(slot()).read().v\n}"
  print "/// A handle is a struct that holds an address, so a `view` of one needs a place that holds the struct."
  print "fn lend<L: ?Discard, T: ?Discard>(at: L, home: u64, p: u64) -> view T from { at } needs { std.Unsafe, rt.Pg } fails { pgood.Error } {\n    let place = pgsys.MemoryContextAlloc(std.ffi.MutPtr.from_raw(home), 8)?.raw()\n    std.ffi.MutPtr.from_raw<u64>(place).write(p)\n    at_address<L, T>(at, place)\n}"
  print "fn not_joined<T: ?Discard>() -> T { assert false\n    not_joined<T>() }"
  print "fn anchor<L: ?Discard>(at: L) -> view Anchor from { at } needs { std.Unsafe, rt.Pg } { at_address<L, Anchor>(at, slot()) }"
  print "fn current() -> u64 needs { std.Unsafe, rt.Pg } { pgsys.Globals.CurrentMemoryContext().read().raw() }"
  print "/// The author's state behind a `void *`: its address, and back."
  print "fn address_of<T>(x: view T) -> u64 needs { std.Unsafe, rt.Pg } {\n    std.ffi.MutPtr.from_raw<Lent<T>>(slot()).write(Lent { v: x })\n    std.ffi.MutPtr.from_raw<u64>(slot()).read()\n}"
  print "fn aim<T>(mut w: Vec<Vec<T>>, p: u64, n: u64) needs { std.Unsafe, rt.Pg } {\n    std.ffi.MutPtr.from_raw<Lent<Vec<T>>>(slot()).write(Lent { v: w[0] })\n    let h = std.ffi.MutPtr.from_raw<u64>(std.ffi.MutPtr.from_raw<u64>(slot()).read())\n    h.write(p)\n    h.write_at(1, n)\n    h.write_at(2, n)\n}"
  print "\n// ---- for the author's code that has std.Unsafe"
  for (i = 1; i <= nhandles; i++) { t = handles[i]; if (kind[t] == "handle" && t != "Context" && t !~ /_before$/) print "pub fn " method(t, "raw") "(h: " t ") -> u64 { h.p }\npub fn " method(t, "lent") "(cx: Context, p: u64) -> view " t " from { cx } needs { std.Unsafe, rt.Pg } fails { pgood.Error } { lend<Context, " t ">(cx, cx.p, p)? }" }
  print "pub fn Context.raw(cx: Context) -> u64 { cx.p }"
  for (s = 1; s <= nservices; s++) if (services[s] !~ /_calls(_anytime)?$/) { print "\npub layer " services[s] ".Live: " services[s] " needs { std.Unsafe, Below } {"
    for (i = 1; i <= nops[services[s]]; i++) operation(ops[services[s], i]); print "}" }
  for (e = 1; e <= nentries; e++) entry(entries[e])
  print "\n/// Saves what is there and takes its place, for each hook."
  print "pub fn install() needs { std.Unsafe, Below } {"
  for (e = 1; e <= nentries; e++) { id = entry_id(entries[e]); c_side(id); if (KIND != "hook") continue
    print "    { let hook = std.ffi.MutPtr.from_raw<u64>(pgsys.Globals." callback[id] "().raw())\n      let now = hook.read()\n      Entries.before_" id "().write(" (DEFAULT ? "if now == 0 { Entries.default_" id "().raw() } else { now }" : "now") ")\n      hook.write(Entries." id "().raw()) }" }
  print "}"
  split("", t_done)
  for (e = 1; e <= nentries; e++) { id = entry_id(entries[e]); c_side(id); if (KIND != "member") continue
    s = callback[id]; sub(/\..*/, "", s); if (s in t_done) continue; t_done[s] = 1
    print "\n/// The functions of a " s ". The other members are the author's.\npub fn fill_" s "(r: pgsys." s ") -> pgsys." s " needs { std.Unsafe, Below } {\n    pgsys." s " {"
    for (i = 1; i <= nentries; i++) { id = entry_id(entries[i]); if (callback[id] ~ "^" s "\\.") print "        " substr(callback[id], length(s) + 2) ": std.ffi.CFn.from_raw(Entries." id "().raw())" }
    print "        ..r\n    }\n}" }
}
# An operation of a service, over the wrapper with the same name.
function operation(s,   n, p, i, name, head, fails, result, from, base, layer, m, q, by, args, a, before, why, body, r, f, first, id, take, moved, got) {
  signature(s); name = NAME; fails = FAILS; result = RESULT; from = LENDERS; sub(/,.*/, "", from); gsub(/_with_[a-z_]+\./, "_with_", name)
  n = pieces(PARAMS, p); split("", by); split("", type_of); take = ""; moved = 0
  for (i = 1; i <= n; i++) { parameter(p[i]); by[PNAME] = p[i]; type_of[PNAME] = TYPE
    if (HOW == "move") { moved = 1; if (kind[TYPE] == "wrap") take = take "        let " PNAME "_ = " address(TYPE, PNAME) "\n        let " TYPE " { " field[TYPE] ": inner_, .. } = move " PNAME "\n" (inner[TYPE] ~ /^view/ ? "" : "        " unmake(inner[TYPE], "inner_") "\n"); else take = take "        let " PNAME "_ = " PNAME ".p\n        " unmake(TYPE, PNAME) "\n" } }
  head = "    fn " name "(" PARAMS ")" (result == "" ? "" : " -> " result) (fails ? " fails { pgood.Error }" : "") " {"
  if (name ~ /_skip$/ && PARAMS ~ /^move before: [A-Za-z_0-9]+_before$/) { print head "\n        " unmake(TYPE, "before") "\n    }"; return }
  if (name ~ /_next$/ && PARAMS ~ /^move before: /) { before = 1; id = name; sub(/_next$/, "", id); base = "call_" id }
  else { base = name; layer = ""; if (match(name, /_with_[A-Za-z_0-9]+$/)) { base = substr(name, 1, RSTART - 1); layer = substr(name, RSTART + 6) } }
  why = ""; args = ""
  if (!(base in below)) why = "pgsys has no " base
  else { signature(below[base]); r = RESULT; m = pieces(PARAMS, q); if (before) c_side(id)
    for (i = 1; i <= m && why == ""; i++) { parameter(q[i]); f = PNAME; t = TYPE
      if (before) f = i == 1 ? "before" : CNAMES[i - 1]
      if (f in by) { parameter(by[f]); if (HOW == "move") a = "std.ffi.MutPtr.from_raw(" f "_)"
        else if (HOW == "mut" && !kind[TYPE] && TYPE !~ /^([iuf][0-9]+|bool)$/) a = "std.ffi.MutPtr.from_raw(address_of<" TYPE ">(" f "))"
        else a = lower(TYPE, f, t) }
      else if (layer && t ~ /^std\.ffi\.CFn/) a = "std.ffi.CFn.from_raw(Entries." given_to(base, f) "().raw())"
      else if (index(nulls[base], " " f " ")) a = "std.ffi.MutPtr.null()"
      else a = ""
      if (a == "") why = f in by ? "no way to give " f " as " t : "nothing is said about the argument " f
      args = args (i > 1 ? ", " : "") a }
    if (why == "" && result != "" && r == "") why = "a result made of outputs: " result }
  if (why == "") { got = "pgsys." base "(" args ")" (below[base] ~ / fails \{/ ? "?" : ""); body = result == "" ? (r == "" ? got : "let _ = " got) : raise(r, got, result, from); if (body == "") why = "no way to give back " r " as " result }
  if (why != "") { print "    // NOT JOINED: " why "\n" head " " (fails ? "fail pgood.Error.new(rt.INTERNAL_ERROR, \"" name " is not joined\")" : "not_joined<" (result == "" ? "()" : result) ">()") " }"; print "join: " name ": " why > "/dev/stderr"; return }
  if (!fails && body ~ /\?/) { body = "try { " body " } catch { _ => " (result == "" ? "{}" : result ~ /^([iuf][0-9]+|bool)$/ ? zero(result) : "not_joined<" result ">()") " }"; if (moved && result == "") body = "if !rt.failed() { " body " }" }
  print head "\n" take "        " body "\n    }"
}
# The entry for the callback that is the argument `f` of `base`.
function given_to(base, f) { if (!((base "_" f) in claim)) die("no claim for " base "(" f ")"); return base "_" f }
# What C calls: makes the handles, provides the services, and turns a failure into the error that waits.
function entry(s,   id, n, p, i, params, make_, given, close_, call, w, by, o, tuple, m, fails) {
  id = entry_id(s); order(id, s); fails = FAILS; w = answer(id); n = pieces(PARAMS, p); params = make_ = given = close_ = ""
  for (i = 1; i <= NC; i++) { params = params (i > 1 ? ", " : "") "a" i ": " WIRE[i]; by[CNAMES[i]] = i }
  for (i = 1; i <= n; i++) { parameter(p[i]); t = bare(TYPE); m = PNAME in by ? "a" by[PNAME] : ""; o = HOW == "" ? "" : HOW " "
    if (PNAME == "before" && HOW == "move") { make_ = make_ "    let before = " t " { p: Entries.before_" id "().read() }\n"; given = given ", move before"; continue }
    if (PNAME == "cx" && !(PNAME in by)) { make_ = make_ "    let cx = Context { p: current(), at: Anchor { id: 0 } }\n"; close_ = close_ "    " unmake("Context", "cx") "\n"; given = given ", cx"; continue }
    if (kind[t] == "handle") { make_ = make_ "    let h" by[PNAME] " = " make(t, m) "\n"; close_ = close_ "    " unmake(t, "h" by[PNAME]) "\n"
      given = given ", " (TYPE ~ /^Option/ ? "if " m " == 0 { .None } else { .Some(h" by[PNAME] ") }" : o "h" by[PNAME]) }
    else if (kind[t] == "value") given = given ", " t " { v: " m " }"
    else if (t ~ /^([iuf][0-9]+|bool)$/) given = given ", " m
    else { make_ = make_ "    let w: Vec<Vec<" t ">> = [[]]\n    aim<" t ">(mut w, " m ", 1)\n"; close_ = close_ "    aim<" t ">(mut w, 0, 0)\n"; given = given ", mut w[0][0]" } }
  call = id "_entry(" substr(given, 3) ")" (fails ? "?" : "")
  if (NOUT) { tuple = RESULT ~ /^\(/; call = "let r = " call; for (i = 1; i <= NOUT; i++) { t = RESULT; if (tuple) { m = pieces(substr(RESULT, 2, length(RESULT) - 2), p); t = p[i + (CRESULT == "void" ? 0 : 1)] }
      call = call "\n        std.ffi.MutPtr.from_raw<" t ">(a" OUTS[i] ").write(r" (tuple ? "." (i - 1 + (CRESULT == "void" ? 0 : 1)) : "") ")" }
    if (CRESULT != "void") call = call "\n        out = r.0" }
  else if (w != "") { t = RESULT; if (kind[t] == "value") call = "out = " call ".v"; else if (t ~ /^([iuf][0-9]+|bool)$/) call = "out = " call; else call = "let r = " call "\n        out = " address(t, "r") }
  print "\n@export(\"joined_" id "\") pub fn " id "_from_c(" params ")" (w == "" ? "" : " -> " w) " { " (own ? "provide { " own " } { " : "") "provide { std.Unsafe, Below } { provide { Transaction.Live, Backend.Live" (nops["Chain"] ? ", Chain.Live" : "") " } {"
  if (make_ ~ /lease: at/) print "    let at = Anchor { id: 0 }"
  printf "%s", make_; if (w != "") print "    let out: " w " = " zero(w)
  if (fails) print "    try {\n        " call "\n    } catch { e => rt.hand_over(e) }"; else print "    {\n        " call "\n    }"
  printf "%s", close_; if (w != "") print "    out"
  print "} } }" (own ? " }" : "")
}
