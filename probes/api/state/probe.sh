# proves: API-P1, API-P5: a Blood value with owned fields lives behind a C handle, survives failures and traps, and is freed; C memory can be changed by value or in place
# needs: blood
# modes: dev release
blood_lib . s.a; must ${CC:-clang} -O2 host.c s.a -lm -o host
./host > got 2>&1; same "states and C memory" expected got
is "slots in the table" 65535 "$(./host slots)"
./host control > got 2>&1
is "control: without the put-then-drop step, trapped states fill the table" "dropped after a trap without the extra step: 0, table full: 1" "$(cat got)"
