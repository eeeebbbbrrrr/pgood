# proves: TOOLING-R1 (std part), T1, R9: a Blood program can parse commands, run and time out programs, lock, write files in one step, take signals, detach, exec and pick a port
# needs: blood
# modes: dev release
must blood build cli_probe.main "--$MODE" -o pgood
until_file() { local i=0; while [ ! -s "$1" ] && [ $i -lt 200 ]; do sleep 0.05; i=$((i+1)); done; [ -s "$1" ] || bad "setup: $1 never appeared"; }
code() { "$@" > out 2>&1; echo $?; }

# Commands and exit statuses (06, section 2.2)
is "words, flags and options in any order" "words=pg17|geo release=false keep=true jobs=4" "$(./pgood test pg17 -j 4 geo --keep)"
is "bad usage exits 2" 2 "$(code ./pgood tset)"; has "and suggests the command" "similar subcommand exists: 'test'" out
is "an unknown flag exits 2" 2 "$(code ./pgood test --relase)"; has "and suggests the flag" "'--release'" out
is "found failures exit 1" 1 "$(code ./pgood fail)"
is "doc comments become help" 0 "$(code ./pgood test --help)"; has "help text" "Keep the cluster and its logs" out
is "completions for zsh" 0 "$(code ./pgood --completions zsh)"; has "completion script" "^#compdef" out

# Processes
is "output and status are kept apart" "code(3) out=[hi] err=[bad]" "$(./pgood capture --ms 9000 -- sh -c 'echo hi; echo bad >&2; exit 3')"
is "PG* variables do not reach a child" "code(0) out=[unset] err=[]" "$(PGHOST=elsewhere ./pgood capture --ms 9000 -- sh -c 'echo ${PGHOST:-unset}')"
is "control: PGHOST was set" elsewhere "$(PGHOST=elsewhere sh -c 'echo ${PGHOST:-unset}')"
is "a missing program is an error" 4 "$(code ./pgood capture --ms 9000 -- /no/such/program)"; has "that names it" /no/such/program out
is "a program over its time is stopped" 4 "$(code ./pgood capture --ms 300 -- sh -c 'sleep 60 & echo $! > grandchild; wait')"; has "and named" "timed out" out
sleep 0.3; if kill -0 "$(cat grandchild)" 2>/dev/null; then note "a timeout leaves the program's own children running"; kill "$(cat grandchild)"; else note "a timeout stops the program's own children too"; fi
pid=$(./pgood detach -- sleep 60); is "a detached program outlives the tool" sleep "$(ps -o comm= -p "$pid" | sed 's|.*/||')"; kill "$pid"
sh -c 'echo $$ > pid; exec ./pgood exec -- /bin/sh -c "echo \$\$"' > out; same "exec keeps the process, so signals and the terminal go to psql" pid out

# Locks
./pgood hold --path lock -- sh -c 'echo x > held; while [ ! -e release ]; do sleep 0.05; done' > /dev/null & until_file held
is "a second process sees the lock" busy "$(./pgood try --path lock)"
touch release; wait; is "control: and sees it released" free "$(./pgood try --path lock)"
rm -f held release; ./pgood hold --path lock -- sh -c 'echo $$ > held; exec sleep 60' > /dev/null & p=$!; until_file held
kill -9 $p; wait $p 2>/dev/null; is "a killed holder leaves nothing locked, even with its child alive" free "$(./pgood try --path lock)"; kill "$(cat held)"

# Files
echo old > f; ln f before; ./pgood abandon --path f; is "a replacement given up leaves the old file" old "$(cat f)"
is "and no temporary file" "" "$(ls -A | grep -E '^\.?f.+|tmp' )"
./pgood put --path f --text new; is "a replaced file" new "$(cat f)"; is "is a new file, so whoever has the old one keeps it" old "$(cat before)"

# Signals and the terminal
for s in INT TERM; do rm -f ready; ./pgood signal --ready ready > out & p=$!; until_file ready; kill -$s $p; wait $p; is "SIG$s can be handled" "got Signal.$(echo $s | cut -c1)$(echo $s | cut -c2- | tr A-Z a-z)" "$(cat out)"; done
./pgood tty > out; is "a file is not a terminal" "not a terminal" "$(cat out)"
if [ "$OS" = darwin ]; then script -q /dev/null ./pgood tty < /dev/null > out; else script -qec './pgood tty' /dev/null < /dev/null > out; fi
is "a terminal is one" terminal "$(tr -d '\r\004\b^D' < out)"

# Ports (section 5.5). Blood's listener is the program in the way; the search must step over it.
first=$(./pgood port --from $((20000 + $$ % 7000))); rm -f ready; mkfifo hold; ./pgood occupy --port "$first" --ready ready < hold & exec 9> hold; until_file ready
next=$(./pgood port --from "$first"); [ "$next" -gt "$first" ] && [ "$next" -lt 28000 ] && ok "a port in use is skipped" || bad "a port in use is skipped" "$first then $next"
exec 9>&-; wait; is "control: it is offered again once free" "$first" "$(./pgood port --from "$first")"
note "program size: $(($(wc -c < pgood) / 1024)) kB"
