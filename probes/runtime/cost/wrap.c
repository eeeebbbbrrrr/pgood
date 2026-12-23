#include "frame.h"
extern int32 rt_noop(int32), rt_index(int32), rt_guarded(int32, int32 *), rt_nothrow(int32), rt_checks(int32, int32 *);
pg_noinline static int32 add1(int32 x) { if (x == PG_INT32_MAX) elog(ERROR, "overflow"); return x + 1; }
int32 rt_guarded_add(int32 x, int32 *o) { PGOOD_TRY(); *o = add1(x); PGOOD_END(); }
int32 rt_nothrow_add(int32 x) { return add1(x); }

F(bare) { PG_RETURN_INT32(PG_GETARG_INT32(0)); }
F(noop) { int32 r = 0; ENTER((r = rt_noop(PG_GETARG_INT32(0)), 0)); PG_RETURN_INT32(r); }
F(armed) { int32 r = 0; ENTER((r = rt_index(PG_GETARG_INT32(0)), 0)); PG_RETURN_INT32(r); }
F(guarded) { int32 o = 0; ENTER(rt_guarded(PG_GETARG_INT32(0), &o)); PG_RETURN_INT32(o); }
F(nothrow) { int32 r = 0; ENTER((r = rt_nothrow(PG_GETARG_INT32(0)), 0)); PG_RETURN_INT32(r); }
F(checks) { int32 o = 0; ENTER(rt_checks(PG_GETARG_INT32(0), &o)); PG_RETURN_INT32(o); }
/* Calls a function n times the way the executor does, without the rest of the executor. */
F(drive)
{
	FmgrInfo	fi;
	int64		n = PG_GETARG_INT64(1),
				sum = 0;

	fmgr_info(PG_GETARG_OID(0), &fi);
	while (n-- > 0)
		sum += DatumGetInt32(FunctionCall1(&fi, Int32GetDatum(1)));
	PG_RETURN_INT64(sum);
}
