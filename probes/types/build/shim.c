#include "shim.h"
#include "portability/instr_time.h"
FN(add_fill, "vv") FN(add_set, "vv") FN(add_vec, "vv") FN(half, "w") FN(initials, "vw") FN(ints, "w") FN(points, "w")

/* The same function in C, to compare with. */
static Datum add_c(PG_FUNCTION_ARGS)
{
	uint64 p, data; const double *a, *b; double *r; uint8 nulls; uint64 len;
	pgt_array(PG_GETARG_DATUM(0), 8, &nulls); a = pgt_slot.p; len = pgt_slot.n;
	pgt_array(PG_GETARG_DATUM(1), 8, &nulls); b = pgt_slot.p;
	pgt_new_array((uint64) CurrentMemoryContext, FLOAT8OID, 8, len, &p, &data);
	r = (double *) data;
	for (uint64 i = 0; i < len; i++) r[i] = a[i] + b[i];
	return p;
}
static Datum only_alloc(PG_FUNCTION_ARGS)
{
	uint64 p, data; uint8 nulls;
	pgt_array(PG_GETARG_DATUM(0), 8, &nulls);
	pgt_new_array((uint64) CurrentMemoryContext, FLOAT8OID, 8, pgt_slot.n, &p, &data);
	return p;
}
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
