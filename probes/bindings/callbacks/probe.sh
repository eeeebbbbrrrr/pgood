# proves: API-23, RULES-W6, RULES-W7: callbacks as the analyzer writes them, joined with generated bindings and generated C, run in real servers: two chained hooks, the callback of an index build, an index access method; an error, a trap and a Postgres error in each leave a session that works
# needs: blood
[ -n "${PG_SOURCES:-}" ] || skip "set PG_SOURCES to three or more built Postgres source trees, each with an installed server in it"
[ "$(echo $PG_SOURCES | wc -w)" -ge 3 ] || skip "give three or more versions: they settle each other's guesses"
TOP=$PWD ROOT=$WORK JOBS=${JOBS:-4}
. "$PROBES/rules/common/analyzer.sh"
. "$PROBES/bindings/common/common.sh"
generator "$ROOT/bindgen"

# What Postgres promises each callback and expects of it: inferred from each version, settled between them.
versions=
for tree in $PG_SOURCES; do
  config=$(ls "$tree"/*/bin/pg_config 2>/dev/null | head -1); [ -n "$config" ] || { note "$tree has no installed server in it"; continue; }
  v=$("$config" --version | sed 's/PostgreSQL //'); v=${v%% *}; mkdir "$TOP/index-$v"; mv rules rules.kept; bindings "${config%/pg_config}" "$TOP/index-$v"; mv rules.kept rules
  analyzer "$tree" -j $JOBS --declarations "$TOP/index-$v/index.txt" --callbacks "$TOP/$v.alone" > "$v.log"; is "$v: the analyzer read all of it" 0 $?; [ -s "$TOP/$v.alone" ] || exit
  versions="$versions $v|$tree|${config%/pg_config}"
done
for x in $versions; do
  v=${x%%|*} x=${x#*|} others=; for y in $versions; do [ "${y%%|*}" = "$v" ] || others="$others --with-callbacks $TOP/${y%%|*}.alone"; done
  analyzer "${x%|*}" -j $JOBS --declarations "$TOP/index-$v/index.txt" $others --header access/tableam.h --blood "$TOP/$v.blood" --callbacks "$TOP/$v.claims" \
    --implement ExecutorStart_hook=ext.OnStart --implement planner_hook=ext.OnPlan --implement IndexAmRoutine=ext.Am:amgettuple \
    --implement 'table_index_build_scan(callback)=ext.OnRow:ext.Rows' > "$v.log"; is "$v: the analyzer wrote the callbacks" 0 $?; [ -s "$TOP/$v.blood" ] || exit
done
for x in $versions; do for m in dev release; do ( . "$TOP/server.sh" ) 2>&1 | sed -E "s/^(ok|FAIL|note) +/&${x%%|*} $m: /"; done; done
