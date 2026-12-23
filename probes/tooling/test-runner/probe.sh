# proves: TOOLING-R2, TOOLING-R8, T7, T8, T9: a Blood program starts a socket-only server that outlives it, runs tests that use plain assert, and tells pass, fail, wrong error, crash and hang apart
# needs: blood pg
. "$PROBES/tooling/common/blood-src.sh"; take pg tls verify
must blood build runner.main --release -o run
blood_lib ext ext.a; shim glue.o glue.c
EXPORTS="Pg_magic_func holds pg_finfo_holds fails pg_finfo_fails dies pg_finfo_dies" link_so ext.so glue.o ext.a
PGD=$WORK/pg; must "$PG_BIN/initdb" -D "$PGD" -U postgres --no-sync -A trust --no-locale -E UTF8
port=$((20000 + $$ % 8000)); export PGPORT=$port
pid=$(./run start "$PG_BIN/postgres" "$PGD" "$WORK" $port "$WORK/pg.log" 2>&1); is "the server is up and is the process we started" "$pid" "$(head -1 "$PGD/postmaster.pid")"
[ "$(ps -o ppid= -p "$pid" | tr -d ' ')" != $$ ] && kill -0 "$pid" && ok "it outlives the program that started it" || bad "it outlives the program that started it"
has "it listens on its socket" "listening on Unix socket" "$WORK/pg.log"; lacks "and on no TCP port" "listening on IPv" "$WORK/pg.log"
"$PG_BIN/psql" -X -h localhost -U postgres -c 'select 1' postgres > out 2>&1 && bad "control: TCP is refused" || ok "control: TCP is refused"
sql -v ON_ERROR_STOP=1 -v so="$PWD/ext.so" -f tests.sql > setup.out || { bad "setup: tests.sql" "$(cat setup.out)"; exit; }

./run test "$WORK" $port > got; is "the run reports failure" 1 $?
line=$(grep -n 'rows + 1' ext/src/ext.blood | cut -d: -f1)
cat > want <<T
a_passes passed
b_inserts passed
c_inserts_too passed
d_assert_fails FAILED XX000: trap: assertion_failed in ext:ext.fails at ext/src/ext.blood:$line
e_wants_this_error passed
f_wants_another_error FAILED 22P02: invalid input syntax for type integer: "x"
g_wants_an_error FAILED expected 22012, but it passed
h_crashes CRASHED
i_after_the_crash passed
j_hangs TIMED OUT
k_after_the_hang passed
T
same "every outcome is told apart, with the test to blame" want got
is "nothing a test wrote is left" 0 "$(sql -c 'select count(*) from seen')"
is "control: exactly one backend died, as planned" 1 "$(crashes)"
start=$(date +%s); kill -INT "$pid"; while kill -0 "$pid" 2>/dev/null && [ $(($(date +%s) - start)) -lt 30 ]; do sleep 0.1; done
has "SIGINT stops it cleanly" "database system is shut down" "$WORK/pg.log"; [ ! -e "$PGD/postmaster.pid" ] && ok "and it removes its PID file" || bad "and it removes its PID file"
