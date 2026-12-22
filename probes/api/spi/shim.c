#include "frame.h"
#include "access/htup_details.h"
#include "catalog/pg_type.h"
#include "utils/portal.h"
PG_MODULE_MAGIC;

typedef struct { uint64 p, n; } Span;
typedef struct { uint32 ty; int32 null; uint64 d; } Arg;

static Span slot;
static bool last_read_only;
Span *sh_slot(void) { return &slot; }

int32 sh_connect(void) { GUARD(SPI_connect()); }
/* After an error the executor may be half-way through, so transaction abort cleans up instead. */
void sh_finish(void) { if (!top->aborted) SPI_finish(); }
bool sh_has_xid(bool whole) { return TransactionIdIsValid(whole ? GetTopTransactionIdIfAny() : GetCurrentTransactionIdIfAny()); }
int32 sh_mark_written(void) { GUARD((void) GetCurrentTransactionId()); }

int32 sh_exec(const uint8 *s, size_t n, const Arg *a, size_t na, bool read_only, uint64 *table, uint64 *rows)
{
	GUARD({
		Oid ty[8]; Datum d[8]; char nulls[8];
		for (size_t i = 0; i < na; i++) { ty[i] = a[i].ty; d[i] = (Datum) a[i].d; nulls[i] = a[i].null ? 'n' : ' '; }
		last_read_only = read_only;
		int rc = SPI_execute_with_args(pnstrdup((const char *) s, n), (int) na, ty, d, nulls, read_only, 0);
		if (rc < 0) elog(ERROR, "SPI: %s", SPI_result_code_string(rc));
		*table = (uint64) SPI_tuptable; *rows = SPI_processed;
	});
}

int64 sh_word(uint64 t, uint64 i, uint32 col, bool *null)
{ SPITupleTable *tt = (SPITupleTable *) t; return DatumGetInt64(heap_getattr(tt->vals[i], col, tt->tupdesc, null)); }
int32 sh_cell(uint64 t, uint64 i, uint32 col, Span *out, bool *null)
{
	GUARD({
		SPITupleTable *tt = (SPITupleTable *) t; Datum d = heap_getattr(tt->vals[i], col, tt->tupdesc, null);
		if (!*null) { text *v = PG_DETOAST_DATUM_PACKED(d); out->p = (uint64) VARDATA_ANY(v); out->n = VARSIZE_ANY_EXHDR(v); }
	});
}
bool sh_inside(uint64 t, uint64 i, uint64 p)
{ HeapTuple h = ((SPITupleTable *) t)->vals[i]; return p >= (uint64) h->t_data && p < (uint64) h->t_data + h->t_len; }
int32 sh_copy(uint64 cx, uint64 p, uint64 n, uint64 *out)
{ GUARD({ char *c = MemoryContextAlloc((MemoryContext) cx, n + 1); memcpy(c, (void *) p, n); *out = (uint64) c; }); }

int32 sh_cursor(const uint8 *s, size_t n, bool read_only, uint64 *portal)
{ GUARD(*portal = (uint64) SPI_cursor_open_with_args(NULL, pnstrdup((const char *) s, n), 0, NULL, NULL, NULL, read_only, 0)); }
int32 sh_fetch(uint64 portal, uint64 old, int64 count, uint64 *table, uint64 *rows)
{ GUARD({ if (old) SPI_freetuptable((SPITupleTable *) old); SPI_cursor_fetch((Portal) portal, true, count); *table = (uint64) SPI_tuptable; *rows = SPI_processed; }); }
void sh_cursor_close(uint64 portal) { if (!top->aborted) SPI_cursor_close((Portal) portal); }

int32 sh_sub_begin(void) { GUARD({ BeginInternalSubTransaction(NULL); MemoryContextSwitchTo(cxt_); }); }
int32 sh_sub_commit(void) { GUARD({ ReleaseCurrentSubTransaction(); MemoryContextSwitchTo(cxt_); CurrentResourceOwner = f_->owner; }); }

extern int32 x_names(uint64, int64, bool *), x_count(int32, int64 *), x_only_query(bool, int64 *), x_batches(int64, int64 *, int64 *), x_fail(int32, int64 *);
PG_FUNCTION_INFO_V1(names);
Datum names(PG_FUNCTION_ARGS)
{
	bool borrowed = false; Frame f; int32 rc; char *r;
	enter(&f); rc = x_names((uint64) CurrentMemoryContext, PG_GETARG_INT64(0), &borrowed);
	r = rc == 0 && f.own ? MemoryContextStrdup(f.cxt, f.own) : NULL; leave(&f, rc);
	PG_RETURN_TEXT_P(cstring_to_text(psprintf("%s borrowed=%d", r, borrowed)));
}
PG_FUNCTION_INFO_V1(insert_then_count);
Datum insert_then_count(PG_FUNCTION_ARGS) { int64 v = 0; ENTRY(x_count(PG_GETARG_INT32(0), &v)); PG_RETURN_INT64(v); }
PG_FUNCTION_INFO_V1(only_query);
Datum only_query(PG_FUNCTION_ARGS) { int64 v = 0; ENTRY(x_only_query(PG_GETARG_BOOL(0), &v)); PG_RETURN_BOOL(last_read_only); }
PG_FUNCTION_INFO_V1(batches);
Datum batches(PG_FUNCTION_ARGS) { int64 v = 0, n = 0; ENTRY(x_batches(PG_GETARG_INT64(0), &n, &v)); PG_RETURN_TEXT_P(cstring_to_text(psprintf(INT64_FORMAT " in " INT64_FORMAT, v, n))); }
PG_FUNCTION_INFO_V1(fail_open);
Datum fail_open(PG_FUNCTION_ARGS) { int64 v = 0; ENTRY(x_fail(PG_GETARG_INT32(0), &v)); PG_RETURN_INT64(v); }
