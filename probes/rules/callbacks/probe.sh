# proves: API-23, RULES-W13: Blood entries for Postgres's callbacks, made from source alone, accept correct functions of an extension and refuse wrong ones
# needs: blood
[ -n "${PG_SOURCES:-}" ] || skip "set PG_SOURCES to one or more built Postgres source trees"
[ "$(echo $PG_SOURCES | wc -w)" -ge 3 ] || skip "give three or more versions: they settle each other's guesses"
. "$PROBES/rules/common/analyzer.sh"
. "$PROBES/bindings/common/common.sh"
generator "$WORK/bindgen"
mkdir -p t/src; echo 'Package { name: "t", src: "src" }' > t/package.blood
# The functions that a program leaves out, with the types that their entries ask for.
stubs() {
  sed -nE 's/^pub fn [A-Za-z_0-9]+_entry(\(.*) needs \{([^}]*)\}( fails \{ Error \})? \{ ([A-Za-z_0-9]+)\(.*/\4 fn \4\1 needs {\2}\3/p' "$module" |
    while read -r name stub; do
      if grep -q "^fn $name(" own || [ "$name" = "$missing" ]; then continue; fi
      case $name,$stub in
        on_start,*) echo "$stub { Chain.ExecutorStart_hook_next(move before, queryDesc, eflags)? }" ;;
        on_plan,*) echo "$stub { Chain.planner_hook_next(move before, parse, query_string, cursorOptions, boundParams, $more cx)? }" ;;
        *"fails { Error }") echo "$stub { fail Error { code: 0 } }" ;;
        *"-> bool"*) echo "$stub { false }" ;;
        *) echo "$stub {}" ;;
      esac
    done
}
missing=
check() { { cat "$module"; sed "s/MORE /$typed/; s/PASS /$more/" own; stubs; } > t/src/t.blood; (cd t && blood check .) 2>&1; }
good() { cat > own; runs "$v accepts: $1" check; }
wrong() { cat > own; rejects "$v refuses: $1" "$2" check; }

versions=
for tree in $PG_SOURCES; do
  config=$(ls "$tree"/*/bin/pg_config 2>/dev/null | head -1)
  [ -n "$config" ] || { note "$tree has no installed server in it, so its declarations are unknown"; continue; }
  v=$("$config" --version | sed 's/PostgreSQL //'); v=${v%% *}
  bindings "${config%/pg_config}" "$WORK/pgsys-$v"
  index=$(find "$WORK/pgsys-$v" -name index.txt | head -1)
  analyzer "$tree" -j 4 --declarations "$index" --callbacks "$v.alone" > "$v.log"; is "$v: the analyzer read all of it" 0 $?
  versions="$versions $v|$tree|$index"
done
for x in $versions; do
  v=${x%%|*}; x=${x#*|}; tree=${x%|*} index=${x#*|} module=$WORK/$v.blood others=
  for y in $versions; do [ "${y%%|*}" = "$v" ] || others="$others --with-callbacks ${y%%|*}.alone"; done
  analyzer "$tree" -j 4 --declarations "$index" $others --header access/tableam.h --blood "$module" --callbacks "$v.claims" --check \
    --implement ExecutorStart_hook=on_start --implement planner_hook=on_plan --implement IndexAmRoutine=my_:amgettuple \
    --implement 'table_index_build_scan(callback)=on_row' > "$v.log"
  is "$v: the analyzer wrote the entries" 0 $?
  note "$v: $(grep 'callbacks settled' "$v.log"), and $(grep 'facts about' "$v.log")"
  is "$v: what is open is written above an entry" yes "$(grep -B4 '^pub fn ExecutorStart_hook_entry' "$module" | grep -q '^/// OPEN: whether the hook that was there before' && echo yes)"
  is "$v: an optional member that was not asked for has no entry" 0 "$(grep -c '^pub fn IndexAmRoutine_ammarkpos_entry' "$module")"

  more= typed=                                                      # the planner has one more parameter from 19 on
  if grep -q '^pub fn planner_hook_entry(.* es: ' "$module"; then more='es, ' typed='es: Option<view ExplainState>, '; fi
  : > own; runs "$v: entries with nothing but the right types are valid" check

  # A hook with a chain.
  good "a hook that calls the one before it" <<'B'
fn on_start(q: QueryDesc, flags: i32, move before: ExecutorStart_hook_before) needs { Transaction, Backend, Chain } fails { Error } { Chain.ExecutorStart_hook_next(move before, q, flags)? }
B
  good "a hook that raises an error on one path, and says that it drops the rest" <<'B'
fn on_start(q: QueryDesc, flags: i32, move before: ExecutorStart_hook_before) needs { Chain } fails { Error } {
    if flags == 1 { Chain.ExecutorStart_hook_skip(move before)
        fail Error { code: 1 } }
    Chain.ExecutorStart_hook_next(move before, q, flags)?
}
B
  wrong "a hook that forgets the one before it" linear_not_consumed <<'B'
fn on_start(q: QueryDesc, flags: i32, move before: ExecutorStart_hook_before) needs { Chain } fails { Error } { let _ = flags }
B
  wrong "a hook that forgets it on one path" linear_not_consumed <<'B'
fn on_start(q: QueryDesc, flags: i32, move before: ExecutorStart_hook_before) needs { Chain } fails { Error } {
    if flags == 1 { return }
    Chain.ExecutorStart_hook_next(move before, q, flags)?
}
B
  wrong "a hook that calls the one before it twice" use_after_move <<'B'
fn on_start(q: QueryDesc, flags: i32, move before: ExecutorStart_hook_before) needs { Chain } fails { Error } {
    Chain.ExecutorStart_hook_next(move before, q, flags)?
    Chain.ExecutorStart_hook_next(move before, q, flags)?
}
B
  wrong "a hook with a parameter of another type" type_mismatch <<'B'
fn on_start(q: Relation, flags: i32, move before: ExecutorStart_hook_before) needs { Chain } fails { Error } { Chain.ExecutorStart_hook_skip(move before) }
B
  good "a planner that hands on what the one before it made" <<'B'
fn on_plan(q: Query, text: Option<view CString>, options: i32, bound: Option<view ParamListInfo>, MORE cx: Context, move before: planner_hook_before) -> view PlannedStmt from { cx } needs { Chain } fails { Error } { Chain.planner_hook_next(move before, q, text, options, bound, PASS cx)? }
B
  wrong "a planner that takes parameters for granted that may be missing" type_mismatch <<'B'
fn on_plan(q: Query, text: Option<view CString>, options: i32, bound: ParamListInfo, MORE cx: Context, move before: planner_hook_before) -> view PlannedStmt from { cx } needs { Chain } fails { Error } { Chain.planner_hook_next(move before, q, text, options, .Some(bound), PASS cx)? }
B
  wrong "a planner that returns nothing" type_mismatch <<'B'
fn on_plan(q: Query, text: Option<view CString>, options: i32, bound: Option<view ParamListInfo>, MORE cx: Context, move before: planner_hook_before) needs { Chain } fails { Error } { Chain.planner_hook_skip(move before) }
B

  # A table.
  good "an index scan step that raises an error" <<'B'
fn my_amgettuple(scan: IndexScanDesc, dir: ScanDirection) -> bool needs { Transaction, Backend } fails { Error } { fail Error { code: 1 } }
B
  missing=my_ambuild
  wrong "a table without a member that Postgres calls unasked" unbound_name </dev/null
  missing=my_amgettuple
  wrong "an optional member that was named but not written" unbound_name </dev/null
  missing=
  wrong "a step that does not say whether it found a row" type_mismatch <<'B'
fn my_amgettuple(scan: IndexScanDesc, dir: ScanDirection) needs { Backend } fails { Error } {}
B
  wrong "a vacuum step that trusts statistics that may be missing" type_mismatch <<'B'
fn my_amvacuumcleanup(info: IndexVacuumInfo, stats: IndexBulkDeleteResult, cx: Context) -> Option<view IndexBulkDeleteResult> from { stats, cx } fails { Error } { .Some(stats) }
B

  # A parameter that is a function.
  good "a row of an index build, counted or refused" <<'B'
fn on_row(index: Relation, tid: ItemPointer, values: Datum_pointer, isnull: bool_pointer, alive: bool, state: Pointer) needs { Backend } fails { Error } { if !alive { fail Error { code: 2 } } }
B
  wrong "a callback that needs a service that Postgres does not give it" service_wiring <<'B'
fn on_row(index: Relation, tid: ItemPointer, values: Datum_pointer, isnull: bool_pointer, alive: bool, state: Pointer) needs { Chain } fails { Error } { let _ = alive }
B
  wrong "a callback that gives away the relation it was only lent" moved_read_param <<'B'
fn on_row(index: Relation, tid: ItemPointer, values: Datum_pointer, isnull: bool_pointer, alive: bool, state: Pointer) needs { Backend } fails { Error } { taken(move index) }
fn taken(move r: Relation) { let Relation { .. } = move r }
B
done
