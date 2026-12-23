#include "shim.h"

extern int32 b_grid(const NullableDatum *, size_t, uint64, NullableDatum *, uint64);
extern int32 b_seen_step(const NullableDatum *, size_t, uint64, NullableDatum *, uint64), b_seen_final(uint64, NullableDatum *, uint64);
extern int32 b_fib_init(const NullableDatum *, size_t, NullableDatum *, uint64), b_fib_next(uint64, NullableDatum *, uint64);
extern int32 b_seen_drop(uint64), b_fib_drop(uint64);

static int64 parked, dropped, empty;   /* states made, callbacks that freed one, callbacks that found none */
static bool dropping = true;           /* false is the control for the leak check */
static void drop(int32 found) { if (found) dropped++; else empty++; }
static void drop_seen(void *p) { if (dropping) drop(b_seen_drop((uint64) p)); }
static void drop_fib(void *p) { if (dropping) drop(b_fib_drop((uint64) p)); }
static void on_reset(MemoryContext c, uint64 p, MemoryContextCallbackFunction fn)
{
	MemoryContextCallback *cb = MemoryContextAlloc(c, sizeof *cb);
	cb->func = fn; cb->arg = (void *) p; MemoryContextRegisterResetCallback(c, cb); parked++;
}

PG_FUNCTION_INFO_V1(grid);
Datum grid(PG_FUNCTION_ARGS)
{
	Frame f; NullableDatum o; int32 rc;
	InitMaterializedSRF(fcinfo, 0);
	enter(&f); rc = b_grid(fcinfo->args, fcinfo->nargs, (uint64) fcinfo->resultinfo, &o, (uint64) f.cxt); leave(&f, rc);
	PG_RETURN_NULL();
}
PG_FUNCTION_INFO_V1(seen_step);
Datum seen_step(PG_FUNCTION_ARGS)
{
	Frame f; NullableDatum o; int32 rc; MemoryContext agg;
	uint64 st = PG_ARGISNULL(0) ? 0 : PG_GETARG_DATUM(0);
	if (!AggCheckCallContext(fcinfo, &agg)) elog(ERROR, "not called by an aggregate");
	if (PG_ARGISNULL(1)) { if (st) PG_RETURN_DATUM(st); PG_RETURN_NULL(); }
	enter(&f); rc = b_seen_step(fcinfo->args + 1, 1, st, &o, (uint64) agg); leave(&f, rc);
	if (!st) on_reset(agg, o.value, drop_seen);
	PG_RETURN_DATUM(o.value);
}
PG_FUNCTION_INFO_V1(seen_final);
Datum seen_final(PG_FUNCTION_ARGS)
{
	Frame f; NullableDatum o; int32 rc;
	if (PG_ARGISNULL(0)) PG_RETURN_INT64(0);
	enter(&f); rc = b_seen_final(PG_GETARG_DATUM(0), &o, (uint64) f.cxt); leave(&f, rc);
	PG_RETURN_DATUM(o.value);
}
PG_FUNCTION_INFO_V1(fib);
Datum fib(PG_FUNCTION_ARGS)
{
	FuncCallContext *fc; Frame f; NullableDatum o; int32 rc;
	if (SRF_IS_FIRSTCALL())
	{
		fc = SRF_FIRSTCALL_INIT();
		enter(&f); rc = b_fib_init(fcinfo->args, 1, &o, (uint64) fc->multi_call_memory_ctx); leave(&f, rc);
		on_reset(fc->multi_call_memory_ctx, o.value, drop_fib);
		fc->user_fctx = (void *) o.value;
	}
	fc = SRF_PERCALL_SETUP();
	enter(&f); rc = b_fib_next((uint64) fc->user_fctx, &o, (uint64) f.cxt); leave(&f, rc);
	if (o.isnull) SRF_RETURN_DONE(fc);
	SRF_RETURN_NEXT(fc, o.value);
}
PG_FUNCTION_INFO_V1(states);
Datum states(PG_FUNCTION_ARGS)
{
	char *s = psprintf("parked %lld, dropped %lld, empty %lld", (long long) parked, (long long) dropped, (long long) empty);
	parked = dropped = empty = 0;
	PG_RETURN_TEXT_P(cstring_to_text(s));
}
PG_FUNCTION_INFO_V1(stop_dropping);
Datum stop_dropping(PG_FUNCTION_ARGS) { dropping = false; PG_RETURN_VOID(); }
