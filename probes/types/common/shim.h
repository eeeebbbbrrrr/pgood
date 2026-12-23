/* The C half of common/pg.blood: guards, counters and the wrapper macro. A stand-in for generated code. */
#include "postgres.h"
#include "fmgr.h"
#include "funcapi.h"
#include "miscadmin.h"
#include "catalog/pg_type.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/expandeddatum.h"
#include "utils/memutils.h"
#include "utils/tuplestore.h"
#if PG_VERSION_NUM >= 160000
#include "varatt.h"
#endif
PG_MODULE_MAGIC;

extern int32 blood_last_trap_code(void);
extern const char *blood_last_trap_msg(void);

typedef struct Frame { struct Frame *prev; MemoryContext cxt; ErrorData *err; char *msg; int code; } Frame;
static Frame *top;

/* Every copy this file makes is counted. Blood reports where its views point, so that a copy made on
 * Blood's side shows up as an address outside the argument. */
static struct { int detoast, unpack, flatten, alloc; int64 copied; const char *where; } n;
typedef struct { const char *p, *end; } Range;
static Range args[4], made;            /* the arguments' own bytes, and what was last read in their place */
static const char *made_what;
static int nargs;

struct { const void *p; uint64 n; } pgt_slot;

#define GUARD(body) Frame *f = top; MemoryContext cxt = CurrentMemoryContext; volatile int32 rc = 0; \
	PG_TRY(); { body; } \
	PG_CATCH(); { top = f; MemoryContextSwitchTo(f->cxt); f->err = CopyErrorData(); FlushErrorState(); MemoryContextSwitchTo(cxt); rc = 1; } \
	PG_END_TRY(); return rc

static void lend(const void *p, uint64 len) { pgt_slot.p = p; pgt_slot.n = len; }
static void remember(void *v, const char *what) { made_what = what; made.p = v; made.end = (char *) v + VARSIZE_ANY(v); }

/* No guard and no palloc: only for contents that are already here. */
int32 pgt_open(Datum d)
{
	struct varlena *v = (struct varlena *) DatumGetPointer(d);
	if (VARATT_IS_COMPRESSED(v) || VARATT_IS_EXTERNAL(v)) return 1;
	lend(VARDATA_ANY(v), VARSIZE_ANY_EXHDR(v));
	return 0;
}
int32 pgt_detoast(Datum d)
{
	GUARD({
		struct varlena *v = pg_detoast_datum_packed((struct varlena *) DatumGetPointer(d));
		n.detoast++; remember(v, "the detoasted copy"); lend(VARDATA_ANY(v), VARSIZE_ANY_EXHDR(v));
	});
}
/* A pointer to contents with a 4-byte header, so that they are aligned. Counts what that took. */
static void *aligned(Datum d)
{
	struct varlena *v = (struct varlena *) DatumGetPointer(d), *r;
	if (!VARATT_IS_EXTENDED(v)) return v;
	r = pg_detoast_datum(v);
	/* An external value also answers yes to VARATT_IS_SHORT, so that test comes last. */
	if (VARATT_IS_EXTERNAL_EXPANDED(v)) { n.flatten++; n.copied += VARSIZE(r); remember(r, "the flattened copy"); }
	else if (VARATT_IS_EXTERNAL(v) || VARATT_IS_COMPRESSED(v)) { n.detoast++; remember(r, "the detoasted copy"); }
	else { n.unpack++; n.copied += VARSIZE(r); remember(r, "the aligned copy"); }
	return r;
}
/* All contents, aligned as they are after a 4-byte header. */
int32 pgt_flat(Datum d) { GUARD({ void *v = aligned(d); lend(VARDATA(v), VARSIZE(v) - VARHDRSZ); }); }
/* Fixed-length elements, in place. Reads an expanded array where it is when its form allows that. */
int32 pgt_array(Datum d, uint32 elem, uint8 *nulls)
{
	GUARD({
		ArrayType *a = NULL;
		if (VARATT_IS_EXTERNAL_EXPANDED(DatumGetPointer(d)))
		{
			ExpandedArrayHeader *e = (ExpandedArrayHeader *) DatumGetEOHP(d);
			if (e->fvalue) { a = e->fvalue; remember(a, "the expanded array"); }
			else if (e->dvalues && !e->dnulls && e->typbyval && e->typlen == 8 && elem == 8)
			{
				made.p = (char *) e->dvalues; made.end = made.p + e->nelems * 8; made_what = "the expanded array";
				*nulls = 0; lend(e->dvalues, e->nelems);
			}
			else a = aligned(d);
		}
		else a = aligned(d);
		if (a) { *nulls = array_contains_nulls(a); lend(ARR_DATA_PTR(a), ArrayGetNItems(ARR_NDIM(a), ARR_DIMS(a))); }
	});
}
int32 pgt_alloc(uint64 c, uint64 len, uint64 *p) { GUARD(*p = (uint64) MemoryContextAlloc((MemoryContext) c, len)); }
void pgt_set_len(uint64 p, uint64 len) { SET_VARSIZE((void *) p, len + VARHDRSZ); }
int32 pgt_new_text(uint64 c, uint64 len, uint64 *p)
{
	GUARD({ n.alloc++; *p = (uint64) MemoryContextAlloc((MemoryContext) c, len + VARHDRSZ); pgt_set_len(*p, len); });
}
int32 pgt_grow(uint64 p, uint64 len, uint64 *q) { GUARD({ n.alloc++; *q = (uint64) repalloc((void *) p, len + VARHDRSZ); }); }
int32 pgt_new_array(uint64 c, uint32 oid, uint64 elem, uint64 len, uint64 *p, uint64 *data)
{
	GUARD({
		Size sz = ARR_OVERHEAD_NONULLS(1) + len * elem;
		ArrayType *a = MemoryContextAllocZero((MemoryContext) c, sz);
		n.alloc++;
		SET_VARSIZE(a, sz); a->ndim = 1; a->elemtype = oid; ARR_DIMS(a)[0] = len; ARR_LBOUND(a)[0] = 1;
		*p = (uint64) a; *data = (uint64) ARR_DATA_PTR(a);
	});
}
void pgt_put(uint64 d, const uint8_t *s, size_t len) { n.copied += len; memcpy((void *) d, s, len); }
void pgt_put8(uint64 d, const double *s, size_t len) { pgt_put(d, (const uint8_t *) s, len * 8); }
void pgt_move_out(uint64 d, uint64 s, uint64 len) { memcpy((void *) d, (void *) s, len); }
void pgt_swap(uint64 a, uint64 b, uint64 len)
{
	char t[1024];
	Assert(len <= sizeof t);
	memcpy(t, (void *) a, len); memcpy((void *) a, (void *) b, len); memcpy((void *) b, t, len);
}
int32 pgt_put_row(uint64 s, const NullableDatum *c, size_t len)
{
	GUARD({
		ReturnSetInfo *r = (ReturnSetInfo *) s; Datum v[8]; bool z[8];
		for (int i = 0; i < len; i++) { v[i] = c[i].value; z[i] = c[i].isnull; }
		tuplestore_putvalues(r->setResult, r->setDesc, v, z);
	});
}
void pgt_raise(int32 code, const uint8_t *m, size_t len)
{
	top->code = code;
	top->msg = MemoryContextAllocZero(top->cxt, len + 1); memcpy(top->msg, m, len);
}

static void saw(const void *p, size_t len)
{
	const char *b = p, *e = b + len;
	n.where = "elsewhere";
	if (made.p && b >= made.p && e <= made.end) n.where = made_what;
	for (int i = 0; i < nargs; i++) if (b >= args[i].p && e <= args[i].end) n.where = "the argument";
}
void pgt_saw1(const void *p, size_t len) { saw(p, len); }
void pgt_saw_at(uint64 p) { saw((void *) p, 1); }
void pgt_saw4(const void *p, size_t len) { saw(p, len * 4); }
void pgt_saw8(const void *p, size_t len) { saw(p, len * 8); }

/* Blood has returned before anything is thrown. */
static void enter(Frame *f) { memset(f, 0, sizeof *f); f->prev = top; f->cxt = CurrentMemoryContext; top = f; }
static void leave(Frame *f, int32 rc)
{
	int trap = blood_last_trap_code();
	top = f->prev; MemoryContextSwitchTo(f->cxt);
	if (trap) ereport(ERROR, (errcode(ERRCODE_INTERNAL_ERROR), errmsg("Blood %s", pstrdup(blood_last_trap_msg()))));
	if (rc && f->err) ReThrowError(f->err);
	if (rc) ereport(ERROR, (errcode(f->code == 2 ? ERRCODE_DATA_CORRUPTED : ERRCODE_NULL_VALUE_NOT_ALLOWED), errmsg("%s", f->msg)));
}
/* KINDS has a letter per argument: v for varlena, p for 16 bytes by reference, w for a word. */
static void note_args(FunctionCallInfo fcinfo, const char *kinds)
{
	nargs = 0; made.p = NULL;
	for (int i = 0; kinds[i]; i++)
	{
		char *p = (char *) DatumGetPointer(fcinfo->args[i].value);
		if (kinds[i] == 'w' || fcinfo->args[i].isnull) continue;
		args[nargs].p = p; args[nargs++].end = p + (kinds[i] == 'v' ? VARSIZE_ANY(p) : 16);
	}
}
#define FN(nm, kinds) \
	extern int32 b_##nm(const NullableDatum *, size_t, NullableDatum *, uint64); \
	PG_FUNCTION_INFO_V1(nm); \
	Datum nm(PG_FUNCTION_ARGS) { Frame f; NullableDatum o = {0, 0}; int32 rc; note_args(fcinfo, kinds); \
		enter(&f); rc = b_##nm(fcinfo->args, fcinfo->nargs, &o, (uint64) f.cxt); leave(&f, rc); \
		fcinfo->isnull = o.isnull; return o.value; }

/* What happened since the last call. */
PG_FUNCTION_INFO_V1(counts);
Datum counts(PG_FUNCTION_ARGS)
{
	char *s = psprintf("%s: detoast %d, unpack %d, flatten %d, alloc %d, copied %lld",
		n.where ? n.where : "-", n.detoast, n.unpack, n.flatten, n.alloc, (long long) n.copied);
	memset(&n, 0, sizeof n);
	PG_RETURN_TEXT_P(cstring_to_text(s));
}
PG_FUNCTION_INFO_V1(form);
Datum form(PG_FUNCTION_ARGS)
{
	void *v = PG_GETARG_POINTER(0);
	PG_RETURN_TEXT_P(cstring_to_text(VARATT_IS_EXTERNAL_EXPANDED(v) ? "expanded" : VARATT_IS_EXTERNAL(v) ? "external" :
		VARATT_IS_COMPRESSED(v) ? "compressed" : VARATT_IS_SHORT(v) ? "short" : "plain"));
}
