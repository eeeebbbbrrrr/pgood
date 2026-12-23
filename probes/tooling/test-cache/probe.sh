# proves: TOOLING-R3: `blood test` caches a pure test and nothing that touches files, sockets or processes, so an outside change is always noticed
# needs: blood
printf abc > state.txt
# One line per test: name, tier, whether the result came from the cache.
results() { blood test --json . > "$1"; tr ',{' '\n\n' < "$1" | awk -F'"' '$2=="name"{n=$4} $2=="tier"{t=$4} $2=="cached" && /true|false/ {print n, t, /true/ ? "cached" : "ran"}' | sort -u; }
results 1.json > first; results 2.json > second
printf '%s\n' "cached.file HostEffectful ran" "cached.process HostEffectful ran" "cached.pure Pure ran" "cached.socket HostEffectful ran" > want; same "the first run runs everything" want first
sed 's/pure Pure ran/pure Pure cached/' want > want2; same "the second takes only the pure test from the cache" want2 second
is "nothing failed" 0 "$(blood test . > out 2>&1; echo $?)"
printf abcd > state.txt; blood test . > out 2>&1; is "an edited file fails its test at once" 1 $?; has "and names it" "cached.file" out
printf abc > state.txt; sed 's/a + b/a + b + 1/' src/cached.blood > n; mv n src/cached.blood
blood test . > out 2>&1; is "control: a pure test runs again when its code changes" 1 $?; has "and fails" "cached.pure" out
