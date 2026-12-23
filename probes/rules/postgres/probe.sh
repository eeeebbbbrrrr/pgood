# proves: RULES-W3, F9: real source, given in PG_SOURCES="/tree /tree": no hole, known answers, a planted throw is found
# needs: blood
[ -n "${PG_SOURCES:-}" ] || skip "set PG_SOURCES to one or more built Postgres source trees"
. "$PROBES/rules/common/analyzer.sh"
for tree in $PG_SOURCES; do
  start=$(date +%s); analyzer "$tree" --all -o all > summary; code=$?; took=$(($(date +%s) - start))
  v=$(sed -nE '1s/Postgres ([^:]*):.*/\1/p' summary)
  is "$v: every file was analyzed or is explained" 0 $code
  note "$v: $(sed -n 1p summary | sed 's/^[^:]*: //'); $(sed -nE '2,5s/^  ([0-9]+) .*(error|unknown|pointer|cannot).*/\2 \1/p' summary | tr '\n' ' ')in ${took} s"

  # Every function the server exports has a fact.
  server=$(ls "$tree/src/backend/postgres" "$tree"/*/bin/postgres 2>/dev/null | head -1)
  if [ -n "$server" ]; then
    if [ "$OS" = darwin ]; then nm -gU "$server" | awk '$2 == "T" {print substr($3, 2)}' | grep -v _mh_execute_header; else nm -D --defined-only "$server" | awk '$2 == "T" {print $3}' | grep -vE '^(_init|_fini|_start)$'; fi | sort -u > exported
    sed -nE 's/^\{"function":"([^"]*)".*/\1/p' all | sort -u > known
    is "$v: each of $(wc -l < exported | tr -d ' ') exported functions has a fact" "" "$(comm -23 exported known | head)"
  fi

  for f in table_open bms_is_member LWLockRelease appendStringInfoString; do is "$v: $f" error "$(value all $f throws)"; done
  for f in MemoryContextSwitchTo list_member_ptr list_length; do is "$v: $f" no "$(value all $f throws)"; done
  is "$v: pfree" indirect "$(value all pfree throws)"
  is "$v: get_rel_name" "itself always current" "$(value all get_rel_name returns_null) $(value all get_rel_name allocates) $(value all get_rel_name context)"
done

# A throw planted in list_member_ptr, in a copy of the last tree.
mkdir copy; (cd "$tree" && tar cf - --exclude='*.o' --exclude='*.dylib' --exclude='*.so' src/Makefile.global src/include src/common src/port src/timezone src/backend) | (cd copy && tar xf -)
f=copy/src/backend/nodes/list.c; rm "$f"
is "control: before planting" no "$(value all list_member_ptr throws)"
awk '/^list_member_ptr\(/ { inside = 1 }
  inside && /^\tforeach/ { print "\tif (list_length(list) == 12345)\n\t\telog(ERROR, \"planted\");\n"; inside = 0 }
  { print }' "$tree/src/backend/nodes/list.c" > "$f"
analyzer copy --all -o planted --why list_member_ptr > why
is "a planted throw is found" error "$(value planted list_member_ptr throws)"
has "and the way to it is shown" 'list.c:[0-9]+: list_member_ptr calls err' why
note "it changes the answer of $(diff all planted | grep -c '^>') functions"
