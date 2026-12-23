/* The baseline: the functions of cost.blood as a C extension writes them, and a loop to time them all with. */
#include "postgres.h"
#include "common/int.h"
#include "fmgr.h"
#include "miscadmin.h"
#include "portability/instr_time.h"
#include "utils/lsyscache.h"
#if PG_VERSION_NUM >= 160000
#include "varatt.h"
#endif

/* What the guarded calls call. */
extern int32 one(int32 x);
int32 one(int32 x) { if (x == PG_INT32_MAX) elog(ERROR, "overflow"); return x + 1; }

/* The guard a C author would write. */
static pg_noinline int32 guarded_typlen(Oid oid) { volatile int32 r = 0; PG_TRY(); { r = get_typlen(oid); } PG_CATCH(); { PG_RE_THROW(); } PG_END_TRY(); return r; }
static pg_noinline int32 guarded_one(int32 x) { volatile int32 r = 0; PG_TRY(); { r = one(x); } PG_CATCH(); { PG_RE_THROW(); } PG_END_TRY(); return r; }
static int32 add(int32 a, int32 b) { int32 r; if (unlikely(pg_add_s32_overflow(a, b, &r))) ereport(ERROR, (errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE), errmsg("integer out of range"))); return r; }

PG_FUNCTION_INFO_V1(c_id);
Datum c_id(PG_FUNCTION_ARGS) { PG_RETURN_INT32(PG_GETARG_INT32(0)); }
PG_FUNCTION_INFO_V1(c_add);
Datum c_add(PG_FUNCTION_ARGS) { PG_RETURN_INT32(add(PG_GETARG_INT32(0), PG_GETARG_INT32(1))); }
PG_FUNCTION_INFO_V1(c_text);
Datum c_text(PG_FUNCTION_ARGS) { text *t = PG_GETARG_TEXT_PP(0); const char *p = VARDATA_ANY(t); size_t n = VARSIZE_ANY_EXHDR(t); int32 r = 0;
	for (size_t i = 0; i < n; i++) if (p[i] == 'a') r = add(r, 1);
	PG_RETURN_INT32(r); }
PG_FUNCTION_INFO_V1(c_typlen);
Datum c_typlen(PG_FUNCTION_ARGS) { PG_RETURN_INT32(guarded_typlen(PG_GETARG_OID(0))); }
PG_FUNCTION_INFO_V1(c_calls);
Datum c_calls(PG_FUNCTION_ARGS) { int32 s = 0, n = PG_GETARG_INT32(0); for (int32 i = 0; i < n; i++) s = guarded_one(s); PG_RETURN_INT32(s); }
PG_FUNCTION_INFO_V1(c_owned);
Datum c_owned(PG_FUNCTION_ARGS) { int32 *v = palloc(3 * sizeof(int32)), r; v[0] = PG_GETARG_INT32(0); v[1] = PG_GETARG_INT32(1);
	HOLD_INTERRUPTS(); v[2] = guarded_one(v[0]); RESUME_INTERRUPTS();
	r = v[2]; pfree(v); PG_RETURN_INT32(r); }

/* bench(f, a, b, n): calls f(a, b) n times the way the executor does, and returns ns per call. */
PG_FUNCTION_INFO_V1(bench);
Datum
bench(PG_FUNCTION_ARGS)
{
	FmgrInfo	fi;
	int			n = PG_GETARG_INT32(3);
	instr_time	s, e;
	LOCAL_FCINFO(fc, 2);

	fmgr_info(PG_GETARG_OID(0), &fi);
	InitFunctionCallInfoData(*fc, &fi, 2, InvalidOid, NULL, NULL);
	INSTR_TIME_SET_CURRENT(s);
	for (int i = 0; i < n; i++)
	{
		fc->args[0].value = PG_GETARG_DATUM(1); fc->args[0].isnull = false;
		fc->args[1].value = PG_GETARG_DATUM(2); fc->args[1].isnull = false;
		fc->isnull = false;
		(void) FunctionCallInvoke(fc);
	}
	INSTR_TIME_SET_CURRENT(e);
	INSTR_TIME_SUBTRACT(e, s);
	PG_RETURN_FLOAT8(INSTR_TIME_GET_DOUBLE(e) * 1e9 / n);
}
