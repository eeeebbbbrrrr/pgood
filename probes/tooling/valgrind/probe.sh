# proves: TOOLING-P3: Blood code runs in a backend under Valgrind without reports, and Valgrind sees planted overflows in raw Blood code, in Blood's heap and in a C shim
# needs: blood pg
# platforms: linux
# modes: dev release
command -v valgrind > /dev/null || skip "no valgrind"
cp -R "$PROBES/tooling/common/planted/." .
blood_lib planted p.a --symbols; must clang -g -O1 -fPIC -w $("$PG_BIN/pg_config" --cppflags) -I"$("$PG_BIN/pg_config" --includedir-server)" -c -o wrap.o wrap.c
must clang -g -shared -o planted.so wrap.o p.a
case $("$PG_BIN/pg_config" --cflags --cppflags) in *USE_VALGRIND*) note "the server has USE_VALGRIND" ;; *) note "the server lacks USE_VALGRIND, so palloc overflows would go unseen" ;; esac
pg_up; sql -c "create function planted(int, bigint) returns int as '$PWD/planted.so' language c strict" > out; pg_down fast

# under WHICH PAST   one call in a single-user backend; leaves the reports that mention our library in WHICH-PAST.txt
under() { echo "select planted($1, $2)" | BLOOD_RT_NOCACHE=1 valgrind --quiet --num-callers=16 --keep-debuginfo=yes --log-file=vg.log "$PG_BIN/postgres" --single -D "$PGD" postgres > "$1-$2.out" 2>&1
  has "function $1, $2 past the end: the call returned" 'planted = "1"' "$1-$2.out"
  lacks "Valgrind knows every instruction ($1, $2)" "unrecognised instruction|Illegal instruction" vg.log
  # Reports are separated by lines that hold only the PID.
  sed 's/^==[0-9]*== *//' vg.log | awk -v RS= '/planted/' > "$1-$2.txt"; }
line() { if [ "$MODE" = dev ]; then grep -n "$1" src/planted.blood | head -1 | cut -d: -f1; else grep -n 'match which' src/planted.blood | cut -d: -f1; fi; }
for f in 1 2 3; do under $f 0; is "function $f, correct: no reports" "" "$(cat $f-0.txt)"; done
under 2 1;  has "raw Blood code: invalid write" "Invalid write" 2-1.txt;  has "at its line" "planted\.blood:$(line 'write_at(7')" 2-1.txt
under 1 32; has "Blood's heap: invalid write"   "Invalid write" 1-32.txt; has "at its line" "planted\.blood:$(line 'v.cap')" 1-32.txt
under 3 1;  has "C shim: invalid write"         "Invalid write" 3-1.txt;  has "at its line" "wrap\.c:" 3-1.txt
