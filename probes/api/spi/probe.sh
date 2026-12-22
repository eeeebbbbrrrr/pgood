# proves: API-P3, V5: SPI results are tied to their connection; read_only is chosen as pgrx does, so a function sees its own insert; failures leave SPI usable
# needs: blood pg
# modes: dev release
cp "$PROBES/api/common/frame.h" .
blood_lib . s.a; shim shim.o shim.c -I.; link_so s.so shim.o s.a
pg_up
sql -q -v so="$PWD/s.so" -f probe.sql | plain | grep -v '^LOCATION' > got
same "output" expected got
lacks "SPI has nothing to complain about" "SPI stack|leaked|leak:" "$WORK/pg.log"
no_crash
[ "$MODE" = dev ] || . "$PROBES/api/common/wrong.sh"      # the checker does not depend on the mode or the server
