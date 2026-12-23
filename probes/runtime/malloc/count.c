/* Hidden definitions that win over libc's for this library only. They forward, count, and can refuse. */
#include "postgres.h"
#include "fmgr.h"
#include <errno.h>
#define HID __attribute__((visibility("hidden")))
static int64 bytes, lim = PG_INT64_MAX;

#ifdef __APPLE__
#include <malloc/malloc.h>
#define Z malloc_default_zone()
#define SIZE(p) malloc_size(p)
#define MALLOC(n) malloc_zone_malloc(Z, n)
#define CALLOC(a, b) malloc_zone_calloc(Z, a, b)
#define REALLOC(p, n) malloc_zone_realloc(Z, p, n)
#define ALIGNED(a, n) malloc_zone_memalign(Z, a, n)
#define FREE(p) malloc_zone_free(malloc_zone_from_ptr(p), p)
#else							/* glibc */
#include <malloc.h>
extern void *__libc_malloc(size_t), *__libc_calloc(size_t, size_t), *__libc_realloc(void *, size_t), *__libc_memalign(size_t, size_t);
extern void __libc_free(void *);
#define SIZE(p) malloc_usable_size(p)
#define MALLOC(n) __libc_malloc(n)
#define CALLOC(a, b) __libc_calloc(a, b)
#define REALLOC(p, n) __libc_realloc(p, n)
#define ALIGNED(a, n) __libc_memalign(a, n)
#define FREE(p) __libc_free(p)
#endif

static bool over(size_t n) { return n > PG_INT64_MAX / 2 || bytes + (int64) n > lim; }
static void *took(void *p) { if (p) bytes += SIZE(p); return p; }
HID void *malloc(size_t n) { return over(n) ? NULL : took(MALLOC(n)); }
HID void *calloc(size_t a, size_t b) { return b && a > PG_INT64_MAX / 2 / b || over(a * b) ? NULL : took(CALLOC(a, b)); }
HID void free(void *p) { if (p) { bytes -= SIZE(p); FREE(p); } }
HID int posix_memalign(void **o, size_t a, size_t n) { *o = over(n) ? NULL : took(ALIGNED(a, n)); return *o ? 0 : ENOMEM; }
HID void *
realloc(void *p, size_t n)
{
	int64		old = p ? SIZE(p) : 0;
	void	   *q = over(n) ? NULL : REALLOC(p, n);

	if (q)
		bytes += (int64) SIZE(q) - old;
	return q;
}
int64 rt_held(void) { return bytes; }
PG_FUNCTION_INFO_V1(held); Datum held(PG_FUNCTION_ARGS) { PG_RETURN_INT64(bytes); }
PG_FUNCTION_INFO_V1(allow); Datum allow(PG_FUNCTION_ARGS) { int64 n = PG_GETARG_INT64(0); lim = n ? bytes + n : PG_INT64_MAX; PG_RETURN_VOID(); }
