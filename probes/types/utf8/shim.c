#include "shim.h"
#include <sys/mman.h>
#include <unistd.h>
extern int32 b_text_work(const NullableDatum *, size_t, NullableDatum *, uint64);

/* text_work(bytes, what): the bytes as a text value that ends where an unreadable page begins, so that
 * reading past the end kills the backend. overread is the control. */
static char *guarded(bytea *b)
{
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
	return v;
}
PG_FUNCTION_INFO_V1(text_work);
Datum text_work(PG_FUNCTION_ARGS)
{
	Frame f; NullableDatum o, a[2]; int32 rc;
	a[0].value = PointerGetDatum(guarded(PG_GETARG_BYTEA_PP(0))); a[0].isnull = false; a[1] = fcinfo->args[1];
	enter(&f); rc = b_text_work(a, 2, &o, (uint64) f.cxt); leave(&f, rc);
	PG_RETURN_DATUM(o.value);
}
PG_FUNCTION_INFO_V1(overread);
Datum overread(PG_FUNCTION_ARGS)
{
	bytea *b = PG_GETARG_BYTEA_PP(0);
	PG_RETURN_INT32(((volatile char *) guarded(b))[1 + VARSIZE_ANY_EXHDR(b)]);
}
