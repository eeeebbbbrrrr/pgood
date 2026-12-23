#include "frame.h"
extern int32 rt_deep(int64, int32, int64 *), rt_wide(int64, int64 *), rt_through_sql(int32, int32 *);
extern int32 rt_notes;

F(deep) { int64 o = 0; ENTER(rt_deep(PG_GETARG_INT64(0), PG_GETARG_BOOL(1), &o)); PG_RETURN_INT64(o); }
F(wide) { int64 o = 0; ENTER(rt_wide(PG_GETARG_INT64(0), &o)); PG_RETURN_INT64(o); }
static int32 deepest;
F(through_sql) { int32 o = 0; deepest = PG_GETARG_INT32(0); ENTER(rt_through_sql(PG_GETARG_INT32(0), &o)); PG_RETURN_INT32(o); }
F(defers_missing) { PG_RETURN_INT32(deepest - rt_notes); }
