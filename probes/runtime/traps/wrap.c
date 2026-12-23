#include "frame.h"
extern int32 rt_trap(uint64), rt_leaf(int32), rt_recover(const uint8 *, size_t, int32 *), rt_trap_in_defer(uint64), rt_trap_held(uint64), rt_trap_named(uint64);
extern int64 rt_alloc(int64);
extern int32 rt_notes;

F(trap) { int32 r = 0; ENTER((r = rt_trap(PG_GETARG_INT32(0)), 0)); PG_RETURN_INT32(r); }
F(leaf) { int32 r = 0; ENTER((r = rt_leaf(PG_GETARG_INT32(0)), 0)); PG_RETURN_INT32(r); }
F(recover) { int32 o = 0; ENTER(rt_recover(BYTES(0), &o)); PG_RETURN_TEXT_P(cstring_to_text(unpack_sql_state(o))); }
F(trap_in_defer) { ENTER(rt_trap_in_defer(PG_GETARG_INT32(0))); PG_RETURN_INT32(0); }
F(trap_held) { ENTER((rt_trap_held(PG_GETARG_INT32(0)), 0)); PG_RETURN_INT32(0); }
F(alloc) { int64 r = 0; ENTER((r = rt_alloc(PG_GETARG_INT64(0)), 0)); PG_RETURN_INT64(r); }
F(defers) { PG_RETURN_INT32(rt_notes); }
F(trap_named) { ENTER((rt_trap_named(PG_GETARG_INT32(0)), 0)); PG_RETURN_INT32(0); }
