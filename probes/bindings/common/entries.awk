# Entry points from the @export declarations of Blood's sources. Stands in for the C that CODEGEN-W4 and W5 emit.
# Arguments and results go by value: a body that uses a pointer pays for Blood's whole export boundary.
BEGIN {
  print "#include \"pgood.h\"\nPG_MODULE_MAGIC;"
  put["i32"] = "Int32GetDatum"; put["i64"] = "Int64GetDatum"; put["u64"] = "UInt64GetDatum"
  get["i32"] = "DatumGetInt32"; get["i64"] = "DatumGetInt64"; get["u32"] = "DatumGetObjectId"; get["u64"] = "DatumGetUInt64"
}
match($0, /@export\("[a-z_0-9]+"\)/) {
  body = substr($0, RSTART + 9, RLENGTH - 11); name = body; sub(/^[a-z]+_/, "", name)
  if (body ~ /^sql_/) {
    params = $0; sub(/^[^(]*\([^)]*\)[^(]*\(/, "", params); sub(/\).*/, "", params)
    n = split(params, p, /, */); types = values = ""; arg = 0
    for (i = 1; i <= n; i++) {
      split(p[i], one, /: */); c = one[2]; sub(/^i/, "int", c); sub(/^u/, "uint", c)
      types = types (i > 1 ? ", " : "") c
      values = values (i > 1 ? ", " : "") (one[1] == "fcinfo" ? "(uint64) fcinfo" : get[one[2]] "(fcinfo->args[" arg++ "].value)")
    }
    out = ""; if (match($0, /\) -> [iu][0-9]+/)) out = substr($0, RSTART + 5, RLENGTH - 5)
    c = out; sub(/^i/, "int", c); sub(/^u/, "uint", c)
    call = body "(" values ")"; if (out) call = "ret = " put[out] "(" call ")"
    printf "\nextern %s %s(%s);\nPG_FUNCTION_INFO_V1(%s);\nDatum\n%s(PG_FUNCTION_ARGS)\n{\n\tDatum\t\tret = 0;\n\n\tPGOOD_ENTER(%s, pgood_raise);\n\treturn ret;\n}\n", out ? c : "void", body, n ? types : "void", name, name, call
  } else if (body ~ /^callback_/)    # must not raise
    printf "\nextern void %s(uint64 arg);\nextern void entry_%s(void *arg);\nvoid entry_%s(void *arg) { PGOOD_CALLBACK(%s((uint64) arg)); }\n", body, name, name, body
  else if (body ~ /^main_/)
    printf "\nextern void %s(uint64 arg);\nPGDLLEXPORT void %s(Datum arg);\nvoid %s(Datum arg) { PGOOD_ENTER(%s(arg), pgood_raise); }\n", body, name, name, body
  else if (body == "pg_init")
    printf "\nextern void pg_init(void);\nvoid _PG_init(void) { PGOOD_ENTER(pg_init(), pgood_raise); }\n"
}
