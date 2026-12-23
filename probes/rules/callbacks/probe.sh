# proves: API-23, RULES-W13: Blood entries for Postgres's callbacks, made from source alone, accept correct functions of an extension and refuse wrong ones
# needs: blood
[ -n "${PG_SOURCES:-}" ] || skip "set PG_SOURCES to one or more built Postgres source trees"
[ "$(echo $PG_SOURCES | wc -w)" -ge 3 ] || skip "give three or more versions: they settle each other's guesses"
. "$PROBES/rules/common/analyzer.sh"
. "$PROBES/bindings/common/common.sh"
generator "$WORK/bindgen"
mkdir -p t/src; echo 'Package { name: "t", src: "src" }' > t/package.blood
# A program is written as layers: `== NAME` starts one, and `== rest` starts what stands beside them. What a layer leaves
# out of its service, and layers that are left out altogether, are filled in here.
part() { awk -v want="$1" '/^== /{on = ($2 == want); next} on' own; }
layer() {
  if grep -q "^== $1" own; then needs=$(sed -n "s/^== $1 / /p" own); else case $1 in OnStart | OnPlan) needs=' needs { Chain }' ;; *) needs= ;; esac; fi
  echo "layer $1: $2$needs {"
  part "$1"
  sed -n "/^pub service $2 {/,/^}/p" "$module" | sed -nE 's/^    (fn .*);$/\1/p' | while IFS= read -r op; do
    name=${op#fn }; name=${name%%(*}
    if part "$1" | grep -q "^ *fn $name(" || [ "$name" = "$missing" ]; then continue; fi
    op=${op% fails \{ Error \}}; op=$(echo "$op" | sed -E 's/ from \{[^}]*\}//')
    case $name,$op in
      ExecutorStart_hook,*) echo "fn $name(${op#*\(} fails { Error } { Chain.ExecutorStart_hook_next(move before, queryDesc, eflags)? }" ;;
      planner_hook,*) echo "fn $name(${op#*\(} fails { Error } { Chain.planner_hook_next(move before, parse, query_string, cursorOptions, boundParams, $more cx)? }" ;;
      *"-> bool") echo "$op { false }" ;;
      *"-> "*) echo "$op fails { Error } { fail Error { code: 0 } }" ;;
      *) echo "$op {}" ;;
    esac
  done
  echo "}"
}
missing=
program() {
  cat "$module"
  echo 'pub struct Count { pub rows: u64 }'
  { layer OnStart ExecutorStart_hook_calls; layer OnPlan planner_hook_calls
    layer MyIndex IndexAmRoutine_calls; layer MyIndexAnytime IndexAmRoutine_calls_anytime
    layer OnRow table_index_build_scan_callback_calls; part rest; } | sed "s/MORE /$typed/; s/PASS /$more/"
}
check() { program > t/src/t.blood; (cd t && blood check .) 2>&1; }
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
    --implement ExecutorStart_hook=OnStart --implement planner_hook=OnPlan --implement IndexAmRoutine=MyIndex:amgettuple \
    --implement 'table_index_build_scan(callback)=OnRow:Count' > "$v.log"
  is "$v: the analyzer wrote the entries" 0 $?
  note "$v: $(grep 'callbacks settled' "$v.log"), and $(grep 'facts about' "$v.log")"
  is "$v: what is open is written above an entry" yes "$(grep -B4 '^    fn ExecutorStart_hook(' "$module" | grep -q '^ */// OPEN: whether the hook that was there before' && echo yes)"
  is "$v: an optional member that was not asked for has no entry" 0 "$(grep -c '^pub fn IndexAmRoutine_ammarkpos_entry' "$module")"

  more= typed=                                                      # the planner has one more parameter from 19 on
  if grep -q '^pub fn planner_hook_entry(.* es: ' "$module"; then more='es, ' typed='es: Option<view ExplainState>, '; fi
  : > own; runs "$v: entries with nothing but the right types are valid" check

  # A hook with a chain.
  good "a hook that calls the one before it, in a layer that says nothing about errors" <<'B'
== OnStart needs { Chain }
fn ExecutorStart_hook(q: QueryDesc, flags: i32, move before: ExecutorStart_hook_before) fails { Error } { Chain.ExecutorStart_hook_next(move before, q, flags)? }
B
  good "a hook that raises an error on one path, and says that it drops the rest" <<'B'
== OnStart needs { Chain }
fn ExecutorStart_hook(q: QueryDesc, flags: i32, move before: ExecutorStart_hook_before) fails { Error } {
    if flags == 1 { Chain.ExecutorStart_hook_skip(move before)
        fail Error { code: 1 } }
    Chain.ExecutorStart_hook_next(move before, q, flags)?
}
B
  good "a hook that cannot fail and does not say that it can" <<'B'
== OnStart needs { Chain }
fn ExecutorStart_hook(q: QueryDesc, flags: i32, move before: ExecutorStart_hook_before) { Chain.ExecutorStart_hook_skip(move before) }
B
  wrong "a hook that forgets the one before it" linear_not_consumed <<'B'
== OnStart
fn ExecutorStart_hook(q: QueryDesc, flags: i32, move before: ExecutorStart_hook_before) { let _ = flags }
B
  wrong "a hook that forgets it on one path" linear_not_consumed <<'B'
== OnStart needs { Chain }
fn ExecutorStart_hook(q: QueryDesc, flags: i32, move before: ExecutorStart_hook_before) fails { Error } {
    if flags == 1 { return }
    Chain.ExecutorStart_hook_next(move before, q, flags)?
}
B
  wrong "a hook that calls the one before it twice" use_after_move <<'B'
== OnStart needs { Chain }
fn ExecutorStart_hook(q: QueryDesc, flags: i32, move before: ExecutorStart_hook_before) fails { Error } {
    Chain.ExecutorStart_hook_next(move before, q, flags)?
    Chain.ExecutorStart_hook_next(move before, q, flags)?
}
B
  wrong "a hook with a parameter of another type" type_mismatch <<'B'
== OnStart needs { Chain }
fn ExecutorStart_hook(q: Relation, flags: i32, move before: ExecutorStart_hook_before) { Chain.ExecutorStart_hook_skip(move before) }
B
  good "a planner that hands on what the one before it made" <<'B'
== OnPlan needs { Chain }
fn planner_hook(q: Query, text: Option<view CString>, options: i32, bound: Option<view ParamListInfo>, MORE cx: Context, move before: planner_hook_before) -> view PlannedStmt fails { Error } { Chain.planner_hook_next(move before, q, text, options, bound, PASS cx)? }
B
  wrong "a planner that takes parameters for granted that may be missing" type_mismatch <<'B'
== OnPlan needs { Chain }
fn planner_hook(q: Query, text: Option<view CString>, options: i32, bound: ParamListInfo, MORE cx: Context, move before: planner_hook_before) -> view PlannedStmt fails { Error } { Chain.planner_hook_next(move before, q, text, options, .Some(bound), PASS cx)? }
B
  wrong "a planner that returns nothing" type_mismatch <<'B'
== OnPlan needs { Chain }
fn planner_hook(q: Query, text: Option<view CString>, options: i32, bound: Option<view ParamListInfo>, MORE cx: Context, move before: planner_hook_before) { Chain.planner_hook_skip(move before) }
B

  # A table.
  good "an index scan step that raises an error" <<'B'
== MyIndex
fn amgettuple(scan: IndexScanDesc, dir: ScanDirection) -> bool fails { Error } { fail Error { code: 1 } }
B
  missing=ambuild
  wrong "a table without a member that Postgres calls unasked" layer_service_mismatch </dev/null
  missing=amgettuple
  wrong "an optional member that was named but not written" layer_service_mismatch </dev/null
  missing=
  wrong "a member that the table does not have" layer_service_mismatch <<'B'
== MyIndex
fn amgetnothing(scan: IndexScanDesc) {}
B
  wrong "a step that does not say whether it found a row" type_mismatch <<'B'
== MyIndex
fn amgettuple(scan: IndexScanDesc, dir: ScanDirection) {}
B
  wrong "a vacuum step that trusts statistics that may be missing" type_mismatch <<'B'
== MyIndex
fn amvacuumcleanup(info: IndexVacuumInfo, stats: IndexBulkDeleteResult, cx: Context) -> Option<view IndexBulkDeleteResult> { .Some(stats) }
B
  wrong "a member that needs a transaction where none may be open" missing_provider <<'B'
== MyIndexAnytime needs { Transaction }
fn amvalidate(opclass: u32) -> bool { true }
B

  # A parameter that is a function, with the author's own state.
  good "a row of an index build, counted or refused" <<'B'
== OnRow
fn table_index_build_scan_callback(index: Relation, tid: ItemPointer, values: Datum_pointer, isnull: bool_pointer, alive: bool, mut state: Count) fails { Error } {
    if !alive { fail Error { code: 2 } }
    state.rows += 1
}
B
  good "an index build that hands its state to the callback" <<'B'
== rest
fn build(heap: Relation, index: Relation, info: IndexInfo) -> u64 needs { Transaction } fails { Error } {
    let count = Count { rows: 0 }
    let _ = Transaction.table_index_build_scan_with_OnRow(heap, index, info, true, false, mut count)?
    count.rows
}
B
  wrong "an index build that hands it something else" type_mismatch <<'B'
== rest
struct Other { rows: u64 }
fn build(heap: Relation, index: Relation, info: IndexInfo) needs { Transaction } fails { Error } {
    let count = Other { rows: 0 }
    let _ = Transaction.table_index_build_scan_with_OnRow(heap, index, info, true, false, mut count)?
}
B
  wrong "a callback that takes its state for something else" type_mismatch <<'B'
== rest
struct Other { rows: u64 }
== OnRow
fn table_index_build_scan_callback(index: Relation, tid: ItemPointer, values: Datum_pointer, isnull: bool_pointer, alive: bool, mut state: Other) { state.rows += 1 }
B
  wrong "a callback that needs a service that Postgres does not give it" missing_provider <<'B'
== OnRow needs { Chain }
B
  wrong "a callback that gives away the relation it was only lent" moved_read_param <<'B'
== OnRow
fn table_index_build_scan_callback(index: Relation, tid: ItemPointer, values: Datum_pointer, isnull: bool_pointer, alive: bool, mut state: Count) { taken(move index) }
== rest
fn taken(move r: Relation) { let Relation { .. } = move r }
B
done
