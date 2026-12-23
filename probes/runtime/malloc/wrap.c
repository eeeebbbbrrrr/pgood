#include "frame.h"
extern int64 rt_alloc(int64);
extern int32 rt_trap(uint64);
F(alloc) { int64 r = 0; ENTER((r = rt_alloc(PG_GETARG_INT64(0)), 0)); PG_RETURN_INT64(r); }
F(trap) { ENTER((rt_trap(PG_GETARG_INT32(0)), 0)); PG_RETURN_INT32(0); }
