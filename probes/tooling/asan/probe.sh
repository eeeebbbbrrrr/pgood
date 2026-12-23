# proves: TOOLING-P2: AddressSanitizer inside a server reports a planted overflow in raw Blood code, in a C shim and in Blood's own heap, each with its source line
# needs: blood pg
# modes: dev release
cp -R "$PROBES/tooling/common/planted/." .
# The server itself is not instrumented, so the runtime is loaded into it first.
if [ "$OS" = darwin ]; then lib=$(clang -print-file-name=libclang_rt.asan_osx_dynamic.dylib); var=DYLD_INSERT_LIBRARIES
else lib=$(clang -print-file-name=libclang_rt.asan-$(uname -m).so); [ -f "$lib" ] || lib=$(clang -print-file-name=libclang_rt.asan.so); var=LD_PRELOAD; fi
[ -f "$lib" ] || skip "no shared ASan runtime with this clang"
must blood build planted --emit staticlib "--$MODE" --asan --symbols -o p.a
must clang -g -O1 -fPIC -w -fsanitize=address $("$PG_BIN/pg_config" --cppflags) -I"$("$PG_BIN/pg_config" --includedir-server)" -c -o wrap.o wrap.c
if [ "$OS" = darwin ]; then must clang -g -fsanitize=address -bundle -bundle_loader "$PG_BIN/postgres" -o planted.so wrap.o p.a; must dsymutil planted.so
else must clang -g -fsanitize=address -shared-libasan -shared -o planted.so wrap.o p.a; fi

PGD=$WORK/pg; must "$PG_BIN/initdb" -D "$PGD" -U postgres --no-sync -A trust --no-locale -E UTF8
printf "listen_addresses=''\nunix_socket_directories='$WORK'\nfsync=off\n" >> "$PGD/postgresql.conf"
# start [VAR=VALUE..]   postgres directly: pg_ctl goes through a shell, and macOS drops DYLD_* there
start() { env "$@" "$var=$lib" ASAN_OPTIONS=detect_leaks=0:abort_on_error=1:handle_segv=0:symbolize=1 "$PG_BIN/postgres" -D "$PGD" >> "$WORK/pg.log" 2>&1 & srv=$!
  local i=0; while [ $i -lt 600 ] && [ "$(sql -c 'select 1')" != 1 ]; do sleep 0.1; i=$((i+1)); done; }
stop() { kill -INT $srv; wait $srv; }
again() { local i=0; while [ $i -lt 600 ] && [ "$(sql -c 'select 1')" != 1 ]; do sleep 0.1; i=$((i+1)); done; }   # after a crash
line() { grep -n "$1" "$2" | head -1 | cut -d: -f1; }

start BLOOD_RT_NOCACHE=1; sql -c "create function planted(int, bigint) returns int as '$PWD/planted.so' language c strict" > out   # loads it, so not before the runtime is there
is "control: the same three, one step shorter, are fine" "1 1 1" "$(sql -c 'select planted(1, 0), planted(2, 0), planted(3, 0)' -F ' ')"
# caught LABEL WHICH PAST FRAME   the report must be a heap overflow with FRAME among its first frames
caught() { : > "$WORK/pg.log"; sql -c "select planted($2, $3)" > out; again; cp "$WORK/pg.log" "$2.log"
  has "$1: reported" "AddressSanitizer: heap-buffer-overflow" "$2.log"; grep -A6 'AddressSanitizer: heap-buffer-overflow' "$2.log" | grep -E '^ *#[0-3] ' > "$2.frames"; has "$1: at its line" "$4" "$2.frames"; }
# Release builds inline, and the line table then has only the line of the call in the exported function.
at() { if [ "$MODE" = dev ]; then line "$1" src/planted.blood; else line 'match which' src/planted.blood; fi; }
caught "raw Blood code" 2 1 "planted\.blood:$(at 'write_at(7')"
caught "a C shim" 3 1 "wrap\.c:$(line 'void pl_fill' wrap.c)"
caught "Blood's own heap" 1 32 "planted\.blood:$(at 'v.cap')"
sql -c 'select planted(1, 1)' > out; is "a byte past a Vec's capacity can land in the slack of its block, and goes unseen" 1 "$(cat out)"
stop
start X=1; : > "$WORK/pg.log"; sql -c 'select planted(1, 32)' > out; again; cp "$WORK/pg.log" cached.log; stop
lacks "control: without BLOOD_RT_NOCACHE=1, Blood's allocator hides that one" "AddressSanitizer" cached.log
