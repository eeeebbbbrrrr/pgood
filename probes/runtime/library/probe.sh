# proves: RUNTIME-P11, 7.4: caps: [] blocks the thread pool, and a library installs no signal handlers
# needs: blood
runs "a package with caps: [] compiles" blood check .
cp reject/pool.blood src/
rejects "P11: caps: [] refuses the thread pool" service_wiring blood check .
cp package.blood keep; sed 's/caps: \[\]/caps: [.Scheduler]/' package.blood > p && mv p package.blood
runs "control: with the Scheduler cap the same program compiles" blood check .
rm src/pool.blood; mv keep package.blood
handlers() { nm -u "$1" 2>/dev/null | grep -oE '\b_?(sigaction|sigaltstack|signal)$' | tr -d _ | sort -u | tr '\n' ' '; }
blood_lib . lib.a
is "a library asks for no function that installs a handler" "" "$(handlers lib.a)"
echo 'extern int sigaction(int, const void *, void *); int f(void) { return sigaction(1, 0, 0); }' > c.c; must clang -c c.c -o c.o
is "control: the check would see one" "sigaction " "$(handlers c.o)"
