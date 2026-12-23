#include <stdint.h>
#include <stdio.h>
#include <string.h>

uint64_t cb_hook(uint64_t), cb_deep(uint64_t);
int cb_through_named(void), cb_through_closure(void), blood_last_trap_code(void);
static uint64_t arg;

/* What a generated wrapper does: call, then look at the trap code before anything else. */
int cb_call_named(void) { cb_hook(arg); return blood_last_trap_code() ? -7 : 1; }
int cb_call_closure(uint64_t (*f)(uint64_t)) { f(arg); return blood_last_trap_code() ? -7 : 1; }

int main(int argc, char **argv)
{
	setvbuf(stdout, 0, _IONBF, 0);
	arg = argv[2][0] - '0';
	if (!strcmp(argv[1], "named")) printf("returned %d\n", cb_through_named());
	if (!strcmp(argv[1], "closure")) printf("returned %d\n", cb_through_closure());
	if (!strcmp(argv[1], "deep")) printf("shallow %llu\n", (unsigned long long) cb_deep(100)), cb_deep(100000000), puts("deep returned");
	printf("outer trap %d\n", blood_last_trap_code());
	return 0;
}
