# proves: 05 section 4: scalar settings are one load, checks are pure Blood and may trap, scoped changes are undone on every path
# needs: blood pg
# modes: dev release
SETTINGS="shared_preload_libraries='$PWD/rt.so'
probe.dir='/from/file'"
. "$PROBES/runtime/common/build.sh"
force=debug_parallel_query; [ "$PG_MAJOR" = 15 ] && force=force_parallel_mode
cat > probe.sql <<Q
\\set VERBOSITY verbose
\\echo '-- defaults, the configuration file, then SET'
select read_all();
set probe.rows = 20; set probe.ratio = 0.25; set probe.loud = on; set probe.dir = '/set'; select read_all();
\\echo '-- refused by the range, by the check, by a trap in the check; the old value stays'
set probe.rows = 101; set probe.dir = 'relative'; set probe.dir = '/trap'; show probe.dir;
\\echo '-- the check also runs in a parallel worker as it starts'
set $force = on; select read_all(); reset $force;
\\echo '-- the assign hook only counts, and a rollback counts too'
select change_count() > 0; begin; set probe.rows = 30; rollback; select change_count();
\\echo '-- changed for one closure: returns, Postgres error, trap, author error. Restored each time'
select scoped(0); select read_all();
select scoped(1); select read_all();
select scoped(2); select read_all();
select scoped(3); select read_all();
select many(3000), frame_state(); select read_all();
\\echo '-- control: without a scope the change outlives the function'
select scoped(4) is not null; show probe.rows;
Q
sql -q -f probe.sql | plain | sed -E '/^LOCATION/d; s/(blood):[0-9]+/\1:N/' > got
same "output" expected got
# Only an assert-enabled server wipes freed memory, and 15 keeps settings in malloc memory it does not wipe.
if [ "$ASSERTS" = on ] && [ "$PG_MAJOR" -ge 16 ]; then
  is "control: a pointer kept across SET reads freed memory" 1 "$(q 'select stale_dir()')"
fi
no_crash
pg_down; echo "probe.dir='relative'" >> "$PGD/postgresql.conf"
must "$PG_BIN/pg_ctl" -D "$PGD" -l "$WORK/bad.log" -w start
has "the check runs in the postmaster: a bad value in the file is reported" 'must be an absolute path' "$WORK/bad.log"
is "and the default is used" /default "$(sql -c 'show probe.dir')"
