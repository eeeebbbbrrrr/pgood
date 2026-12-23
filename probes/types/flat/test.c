/* Test material: nanoseconds for one lookup, best of 25 rounds, without the executor or detoasting in the way. */
#include "postgres.h"
#include "fmgr.h"
#include "portability/instr_time.h"
#include "utils/memutils.h"
extern Datum store_get(PG_FUNCTION_ARGS), store_get_bytes(PG_FUNCTION_ARGS);
PG_FUNCTION_INFO_V1(bench);
Datum bench(PG_FUNCTION_ARGS)
{
	PGFunction fn = PG_GETARG_BOOL(0) ? store_get_bytes : store_get;
	Datum m = PointerGetDatum(PG_GETARG_BYTEA_P(1)), key = PG_GETARG_DATUM(2);
	int reps = 20000;
	double best = 1e18;
	MemoryContext cxt = AllocSetContextCreate(CurrentMemoryContext, "bench", ALLOCSET_DEFAULT_SIZES), old = MemoryContextSwitchTo(cxt);
	for (int round = 0; round < 25; round++)
	{
		instr_time t0, t1;
		INSTR_TIME_SET_CURRENT(t0);
		for (int i = 0; i < reps; i++) { DirectFunctionCall2(fn, m, key); MemoryContextReset(cxt); }
		INSTR_TIME_SET_CURRENT(t1); INSTR_TIME_SUBTRACT(t1, t0);
		best = Min(best, INSTR_TIME_GET_DOUBLE(t1) * 1e9 / reps);
	}
	MemoryContextSwitchTo(old);
	PG_RETURN_FLOAT8(best);
}
