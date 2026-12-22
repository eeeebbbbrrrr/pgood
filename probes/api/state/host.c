#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

typedef struct { uint64_t hits; int32_t last; } Pair;
extern uint64_t st_new(void);
extern int32_t st_step(uint64_t h, int32_t mode, int32_t *out);
extern bool st_drop(uint64_t h), st_drop_plain(uint64_t h);
extern void st_by_value(uint64_t addr), st_in_place(Pair *s, uint64_t n, Pair *one);
extern int32_t blood_last_trap_code(void);
extern const char *blood_last_trap_msg(void);

static int32_t out;
static int step(uint64_t h, int mode) { return st_step(h, mode, &out); }

/* Makes, uses and drops N states. Returns how many cycles worked. */
static long cycles(long n, int mode, bool (*drop)(uint64_t))
{
	long good = 0;
	for (long i = 0; i < n; i++) {
		uint64_t h = st_new();
		if (!h) break;
		step(h, mode);
		good += drop(h);
	}
	return good;
}

int main(int argc, char **argv)
{
	setvbuf(stdout, NULL, _IONBF, 0);
	if (argc > 1 && !strcmp(argv[1], "control")) {
		long dropped = cycles(100000, 1, st_drop_plain);
		printf("dropped after a trap without the extra step: %ld, table full: %d\n", dropped, st_new() == 0);
		return 0;
	}
	if (argc > 1) {			/* slots */
		long n = 0;
		while (st_new()) n++;
		printf("%ld\n", n);
		return 0;
	}
	uint64_t a = st_new();
	int r = step(a, 0);
	printf("success: %d, n=%d\n", r, out);
	r = step(a, 2);
	printf("author failure: %d, n=%d\n", r, out);
	r = step(a, 0);
	printf("still usable: %d, n=%d\n", r, out);
	step(a, 1);
	printf("trap: %s\n", strstr(blood_last_trap_msg(), "bounds_check") ? "bounds_check" : "none");
	r = step(a, 0);
	printf("after a trap: %d, trapped again: %d\n", r, blood_last_trap_code() != 0);
	r = st_drop(a);
	printf("dropped: %d, dropped twice: %d\n", r, st_drop(a));
	printf("clean cycles: %ld\n", cycles(300000, 0, st_drop));
	printf("trapping cycles: %ld\n", cycles(200000, 1, st_drop));

	uint64_t p = st_new();
	if (fork() == 0) {
		step(p, 0); r = step(p, 0);
		printf("child: %d, n=%d\n", r, out);
		_exit(0);
	}
	wait(NULL);
	r = step(p, 0);
	printf("parent, untouched by the child: %d, n=%d\n", r, out);

	Pair s[2] = {{1, 2}, {3, 4}}, one = {5, 6};
	st_by_value((uint64_t) s);
	st_in_place(s, 2, &one);
	printf("C memory changed: %llu %d, neighbours kept: %llu %d %d\n", (unsigned long long) s[1].hits, one.last, (unsigned long long) s[0].hits, s[0].last, s[1].last);
	return 0;
}
