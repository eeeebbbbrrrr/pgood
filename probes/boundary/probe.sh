# proves: P1, P2, A1: errors, traps and globals cross the boundary; only the intended symbols are exported
# needs: blood pg
# modes: dev release
EXPORTS="Pg_magic_func $(sed -nE 's/^PG_FUNCTION_INFO_V1\(([a-z_0-9]+)\).*/\1 pg_finfo_\1/p' shim.c | tr '\n' ' ')"
blood_lib boundary b.a; shim shim.o shim.c; link_so b.so shim.o b.a
is "exports exactly the intended symbols" "$(echo $EXPORTS | tr ' ' '\n' | sort)" "$(exported b.so)"
pg_up
sql -v so="$PWD/b.so" -f probe.sql | plain > got
same "output" expected got
no_crash
if [ "$OS" = darwin ]; then   # control: the linker names a symbol nobody defines
  echo 'extern int pgood_nobody(void); int pp_x(void){return pgood_nobody();}' > x.c; shim x.o x.c
  rejects "control: an undefined symbol is found" pgood_nobody ${CC:-clang} -bundle -bundle_loader "$PG_BIN/postgres" x.o -o x.so
else
  echo 'extern int pgood_nobody(void); int pp_x(void){return pgood_nobody();}' > x.c; shim x.o x.c; clang -shared x.o -o x.so
  is "control: an undefined symbol is found" pgood_nobody "$(missing x.so)"
fi
