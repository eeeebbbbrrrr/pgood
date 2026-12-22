# proves: 05 section 4: scalar settings are one load, checks are pure Blood and may trap, scoped changes are undone on every path
# needs: blood pg
# modes: dev release
cp "$PROBES/api/common/frame.h" .
blood_lib . s.a; shim shim.o shim.c -I.; link_so s.so shim.o s.a
pg_up "shared_preload_libraries='$PWD/s.so'" "probe.dir='/from/file'"
force=debug_parallel_query; [ "$PG_MAJOR" = 15 ] && force=force_parallel_mode
sql -q -v so="$PWD/s.so" -v force=$force -f probe.sql | plain | sed -E '/^LOCATION/d; s,#[0-9a-f]{64},,' > got    # a trap in a closure names it by a hash
same "output" expected got
# Only an assert-enabled server wipes freed memory, and 15 keeps settings in malloc memory it does not wipe.
if [ "$(sql -c 'show debug_assertions')" = on ] && [ "$PG_MAJOR" -ge 16 ]; then
  is "control: a pointer kept across SET reads freed memory" t "$(sql -c 'select stale_dir()')"
fi
no_crash
pg_down; echo "probe.dir='relative'" >> "$PGD/postgresql.conf"
must "$PG_BIN/pg_ctl" -D "$PGD" -l "$WORK/bad.log" -w start
has "the check runs in the postmaster: a bad value in the file is reported" 'must be an absolute path' "$WORK/bad.log"
is "and the default is used" /default "$(sql -c 'show probe.dir')"
