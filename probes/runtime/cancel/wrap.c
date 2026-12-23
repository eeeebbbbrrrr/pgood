#include "frame.h"
extern int32 rt_loop(const uint8 *, size_t, int32);

F(loop) { ENTER(rt_loop(BYTES(0), PG_GETARG_INT32(1))); PG_RETURN_INT32(0); }
