#include "frame.h"
extern int32 rt_run(const uint8 *, size_t, int32 *), rt_swallow(const uint8 *, size_t, int32 *), rt_many(const uint8 *, size_t, int32, int32 *),
			rt_first(int32, int32 *), rt_cleanups(int32, int32 *), rt_raise_it(const uint8 *, size_t);
extern int32 rt_notes;

F(run) { int32 o = 0; ENTER(rt_run(BYTES(0), &o)); PG_RETURN_INT32(o); }
F(swallow) { int32 o = 0; ENTER(rt_swallow(BYTES(0), &o)); PG_RETURN_INT32(o); }
F(first) { int32 o = 0; ENTER(rt_first(PG_GETARG_INT32(0), &o)); PG_RETURN_INT32(o); }
F(cleanups) { int32 o = 0; ENTER(rt_cleanups(PG_GETARG_INT32(0), &o)); PG_RETURN_INT32(o); }
F(raise_it) { ENTER(rt_raise_it(BYTES(0))); PG_RETURN_NULL(); }
F(defers) { PG_RETURN_INT32(rt_notes); }

/* Returns the memory that saved errors hold at the end, before the frame is left. */
F(many)
{
	PgoodFrame	f;
	int32		o = 0,
				r;
	int64		held;

	pgood_enter(&f);
	r = rt_many(BYTES(0), PG_GETARG_INT32(1), &o);
	held = f.error_cxt ? MemoryContextMemAllocated(f.error_cxt, true) : 0;
	pgood_leave(&f, r);
	PG_RETURN_TEXT_P(cstring_to_text(psprintf("%d %lld", o, (long long) held)));
}
