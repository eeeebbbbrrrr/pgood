/* Test material: a text value that ends where an unreadable page begins, so that reading past the end kills the backend. */
#include "postgres.h"
#include "fmgr.h"
#if PG_VERSION_NUM >= 160000
#include "varatt.h"
#endif
#include <sys/mman.h>
#include <unistd.h>
uint64 probe_guarded(uint64 bytes)
{
	bytea *b = PG_DETOAST_DATUM_PACKED((Datum) bytes);
	static char *page;
	size_t sz = sysconf(_SC_PAGESIZE), len = VARSIZE_ANY_EXHDR(b);
	char *v;
	if (!page)
	{
		page = mmap(NULL, 2 * sz, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
		if (page == MAP_FAILED || mprotect(page + sz, sz, PROT_NONE)) elog(ERROR, "no guard page");
	}
	if (len > 126) elog(ERROR, "too long for a 1-byte header");
	v = page + sz - len - 1;
	SET_VARSIZE_SHORT(v, len + 1);
	memcpy(v + 1, VARDATA_ANY(b), len);
	return (uint64) v;
}
/* The control. */
PG_FUNCTION_INFO_V1(overread);
Datum overread(PG_FUNCTION_ARGS)
{
	bytea *b = PG_GETARG_BYTEA_PP(0);
	PG_RETURN_INT32(((volatile char *) probe_guarded(PointerGetDatum(b)))[1 + VARSIZE_ANY_EXHDR(b)]);
}
