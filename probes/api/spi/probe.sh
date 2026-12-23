# proves: API-P3, V5: SPI results are tied to their connection; read_only is chosen as pgrx does, so a function sees its own insert; failures leave SPI usable
# needs: blood pg
# modes: dev release
. "$PROBES/runtime/common/build.sh"
sql -q -f probe.sql | plain | grep -v '^LOCATION' | sed -E 's/(blood):[0-9]+/\1:N/' > got
same "output" expected got
lacks "SPI has nothing to complain about" "SPI stack|leaked|leak:" "$WORK/pg.log"
no_crash
PACKAGE=rt; [ "$MODE" = dev ] || . "$PROBES/api/common/wrong.sh"      # the checker does not depend on the mode or the server
