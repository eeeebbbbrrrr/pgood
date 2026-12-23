# proves: AR-12, RUNTIME-W3: no error is lost or invented and every cancel gets out, in every state of a model with up to three nested calls; the real code does the same at every step of up to two
# needs: blood pg
# modes: dev release
mkdir m; cp -R model/. m; cd m || exit
must blood pkg fetch      # what package.lock names, from Blood's repository
blood test . > ../tests 2>&1; runs_ok=$?; is "every state explored; each broken variant caught" 0 $runs_ok; [ $runs_ok = 0 ] || cat ../tests; note "$(grep executed ../tests)"
must blood build model.main --release -o scripts; ./scripts > ../scripts.txt; cd ..; N=$(wc -l < scripts.txt | tr -d ' ')
EXTRA_C=test.c; . "$PROBES/runtime/common/build.sh"
must sql -c "\\copy scripts from 'scripts.txt'"
wrong="select count(*) filter (where answer(script) is distinct from want) || ' of ' || count(*) from scripts"
is "the real code answers every script as the model does" "0 of $N $CLEAN" "$(echo $(q 'set client_min_messages = error' "$wrong" 'select frame_state()'))"
for r in cancel-stays cancel-replaces cancel-wins; do
  OUT=$(q 'set client_min_messages = error' "select play_broken('$r')" "$wrong"); [ "$(echo "$OUT" | tail -1)" != "0 of $N" ] && ok "control: the scripts notice when the real code breaks '$r'" || bad "control: '$r'" "$OUT"
  note "$r: $(echo "$OUT" | tail -1) differ"; done
no_crash
