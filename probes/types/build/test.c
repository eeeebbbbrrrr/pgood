/* Test material: the C baseline for add_*, and a timer. */
#include "postgres.h"
#include "fmgr.h"
#include "catalog/pg_type.h"
#include "portability/instr_time.h"
#include "utils/array.h"
#include "utils/memutils.h"
extern Datum add_fill(PG_FUNCTION_ARGS), add_set(PG_FUNCTION_ARGS), add_vec(PG_FUNCTION_ARGS);

static ArrayType *zeroed(int len)
{
	Size		sz = ARR_OVERHEAD_NONULLS(1) + len * sizeof(float8);
	ArrayType  *a = palloc0(sz);

	SET_VARSIZE(a, sz); a->ndim = 1; a->elemtype = FLOAT8OID; ARR_DIMS(a)[0] = len; ARR_LBOUND(a)[0] = 1;
	return a;
}
static int len_of(ArrayType *a) { return ArrayGetNItems(ARR_NDIM(a), ARR_DIMS(a)); }
static Datum add_c(PG_FUNCTION_ARGS)
{
	ArrayType  *a = PG_GETARG_ARRAYTYPE_P(0), *b = PG_GETARG_ARRAYTYPE_P(1), *r = zeroed(len_of(a));
	const double *x = (double *) ARR_DATA_PTR(a), *y = (double *) ARR_DATA_PTR(b);
	double	   *z = (double *) ARR_DATA_PTR(r);

	for (int i = 0, n = len_of(a); i < n; i++) z[i] = x[i] + y[i];
	PG_RETURN_POINTER(r);
}
static Datum only_alloc(PG_FUNCTION_ARGS) { PG_RETURN_POINTER(zeroed(len_of(PG_GETARG_ARRAYTYPE_P(0)))); }
/* Nanoseconds per element for each way, without the executor. The best of 15 rounds, and every round times
 * all of them, so that other load on the machine hits them alike. */
PG_FUNCTION_INFO_V1(bench);
Datum bench(PG_FUNCTION_ARGS)
{
	PGFunction fn[] = {add_set, add_fill, add_vec, add_c, only_alloc};
	Datum a = PointerGetDatum(PG_GETARG_ARRAYTYPE_P(0)), best[5];
	int len = PG_GETARG_INT32(1), reps = PG_GETARG_INT32(2);
	MemoryContext cxt = AllocSetContextCreate(CurrentMemoryContext, "bench", ALLOCSET_DEFAULT_SIZES), old = MemoryContextSwitchTo(cxt);
	for (int round = 0; round < 15; round++)
		for (int w = 0; w < 5; w++)
		{
			instr_time t0, t1; double ns;
			INSTR_TIME_SET_CURRENT(t0);
			for (int i = 0; i < reps; i++) { DirectFunctionCall2(fn[w], a, a); MemoryContextReset(cxt); }
			INSTR_TIME_SET_CURRENT(t1); INSTR_TIME_SUBTRACT(t1, t0);
			ns = INSTR_TIME_GET_DOUBLE(t1) * 1e9 / reps / len;
			if (round == 0 || ns < DatumGetFloat8(best[w])) best[w] = Float8GetDatum(ns);
		}
	MemoryContextSwitchTo(old);
	PG_RETURN_ARRAYTYPE_P(construct_array(best, 5, FLOAT8OID, 8, FLOAT8PASSBYVAL, TYPALIGN_DOUBLE));
}
