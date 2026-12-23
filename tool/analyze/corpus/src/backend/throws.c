/* `expected` has the right answer for each function here. */
#include "postgres.h"

extern void nobody_knows(void);
int (*hook) (int);				/* not static, or clang would see that nothing sets it */

/* The static check() in other.c throws. This one does not. */
static int check(int x) { return x > 0; }

int quiet_arithmetic(int x) { return x * 3; }
int quiet_static(int x) { return check(x); }
void quiet_libc(char *to, const char *from) { memcpy(to, from, strlen(from) + 1); }
void quiet_assert(int x) { Assert(x > 0); }
void quiet_dead_branch(void) { if (sizeof(int) != 4) ereport(ERROR, errmsg("cannot happen")); }

int quiet_odd(int n);
int quiet_even(int n) { return n == 0 ? 1 : quiet_odd(n - 1); }
int quiet_odd(int n) { return n == 0 ? 0 : quiet_even(n - 1); }

void throws_itself(int x) { if (x < 0) ereport(ERROR, errcode(151027844), errmsg("negative: %d", x)); }
void throws_below(int x) { throws_itself(x); }
void throws_deep(int x) { throws_below(x); }
void throws_in_port(int x) { helper_in_port(x); }
/* Only a warning, but it takes the same road. */
void throws_warning(void) { ereport(WARNING, errmsg("careful")); }
/* Signed overflow is undefined in C. Postgres builds with -fwrapv, which keeps this check. */
int throws_on_overflow(int x) { if (x + 1 < x) ereport(ERROR, errmsg("overflow")); return x + 1; }

int indirect_hook(int x) { return hook ? hook(x) : 0; }
static int by_int(const void *a, const void *b) { return *(const int *) a - *(const int *) b; }
void *indirect_search(int *key, int *xs, int n) { return bsearch(key, xs, n, sizeof(int), by_int); }
void *indirect_alloc(void) { return palloc(8); }
void unknown_external(void) { nobody_knows(); }
