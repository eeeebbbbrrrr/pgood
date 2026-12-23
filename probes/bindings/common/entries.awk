# Entry points from the @export declarations of Blood's sources. Stands in for the C that CODEGEN-W4 and W5 emit.
# Arguments and results go by value: a body that uses a pointer pays for Blood's whole export boundary.
function c_type(t) { if (t == "f64") return "double"; sub(/^i/, "int", t); sub(/^u/, "uint", t); return t }
BEGIN {
  print "#include \"pgood.h\""
  split(module, m, " ")
  if (module) printf "#ifdef PG_MODULE_MAGIC_EXT\nPG_MODULE_MAGIC_EXT(.name = \"%s\", .version = \"%s\");\n#else\nPG_MODULE_MAGIC;\n#endif\n", m[1], m[2]
  else print "PG_MODULE_MAGIC;"
  put["i32"] = "Int32GetDatum"; put["i64"] = "Int64GetDatum"; put["u64"] = "UInt64GetDatum"; put["f64"] = "Float8GetDatum"; put["bool"] = "BoolGetDatum"
  get["i32"] = "DatumGetInt32"; get["i64"] = "DatumGetInt64"; get["u32"] = "DatumGetObjectId"; get["u64"] = "DatumGetUInt64"; get["f64"] = "DatumGetFloat8"; get["bool"] = "DatumGetBool"
}
match($0, /@export\("[a-z_0-9]+"\)/) {
  body = substr($0, RSTART + 9, RLENGTH - 11); name = body; sub(/^[a-z]+_/, "", name)
  params = $0; sub(/^[^(]*\([^)]*\)[^(]*\(/, "", params); sub(/\).*/, "", params)
  n = split(params, p, /, */); types = values = given = named = ""; arg = 0
  for (i = 1; i <= n; i++) {
    split(p[i], one, /: */); c = c_type(one[2]); comma = i > 1 ? ", " : ""
    types = types comma c; named = named comma c " a" i; given = given comma "a" i
    values = values comma (one[1] == "fcinfo" ? "(uint64) fcinfo" : get[one[2]] "(fcinfo->args[" arg++ "].value)")
  }
  if (!n) types = named = "void"
  out = ""; if (match($0, /\) -> ([iuf][0-9]+|bool)/)) out = substr($0, RSTART + 5, RLENGTH - 5)
  c = out ? c_type(out) : "void"
  if (body ~ /^sql_/) {
    call = body "(" values ")"; if (out) call = "ret = " put[out] "(" call ")"
    printf "\nextern %s %s(%s);\nPG_FUNCTION_INFO_V1(%s);\nDatum\n%s(PG_FUNCTION_ARGS)\n{\n\tDatum\t\tret = 0;\n\n\tPGOOD_ENTER(%s, pgood_raise);\n\treturn ret;\n}\n", c, body, types, name, name, call
  } else if (body ~ /^(hook|callback)_/) {    # what Postgres calls through a pointer; a callback must not raise
    call = body "(" given ")"
    printf "\nextern %s %s(%s);\nextern %s entry_%s(%s);\n%s\nentry_%s(%s)\n{\n", c, body, types, c, name, types, c, name, named
    if (out) { print "\t" c "\t\tret = 0;\n"; call = "ret = " call }
    print "\t" (body ~ /^hook_/ ? "PGOOD_ENTER(" call ", pgood_raise)" : "PGOOD_CALLBACK(" call ")") ";" (out ? "\n\treturn ret;" : "") "\n}"
  } else if (body == "log_emit_log")          # the rest of the chain runs when Blood has returned
    printf "\nextern void log_emit_log(uint64 arg);\nextern void entry_emit_log(ErrorData *e);\nvoid entry_emit_log(ErrorData *e) { PGOOD_LOG(log_emit_log((uint64) e)); chain_emit_log(e); }\n"
  else if (body ~ /^main_/)
    printf "\nextern void %s(uint64 arg);\nPGDLLEXPORT void %s(Datum arg);\nvoid %s(Datum arg) { PGOOD_ENTER(%s(arg), pgood_raise); }\n", body, name, name, body
  else if (body == "pg_init")
    printf "\nextern void pg_init(void);\nvoid _PG_init(void) { PGOOD_ENTER(pg_init(), pgood_raise); }\n"
}
