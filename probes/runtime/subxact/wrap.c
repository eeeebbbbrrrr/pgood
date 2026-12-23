#include "frame.h"
#include "storage/lwlock.h"
extern int32 rt_nested(const uint8 *, size_t, int32 *), rt_left_open(void), rt_dropped_inside(void), rt_trap_inside(uint64), rt_commit_then_trap(uint64), rt_under_lock(int32 *);

static ResourceOwner marked;
static LWLock lock;
void rt_owner_mark(void) { marked = CurrentResourceOwner; }
int32 rt_owner_same(void) { return marked == CurrentResourceOwner; }
void rt_lock(void) { LWLockInitialize(&lock, LWTRANCHE_FIRST_USER_DEFINED - 1); LWLockAcquire(&lock, LW_EXCLUSIVE); }
void rt_unlock(void) { LWLockRelease(&lock); }
int32 rt_locked(void) { return LWLockHeldByMe(&lock); }
int32 rt_leaves_one_open(void) { PGOOD_TRY(); BeginInternalSubTransaction(NULL); elog(ERROR, "C code failed"); PGOOD_END(); }
int32 rt_commit(void) { PGOOD_TRY_XACT(); SPI_connect_ext(SPI_OPT_NONATOMIC); SPI_commit(); SPI_finish(); PGOOD_END(); }

F(nested)
{
	ResourceOwner before = CurrentResourceOwner;
	MemoryContext cxt = CurrentMemoryContext;
	int32		o = 0;

	ENTER(rt_nested(BYTES(0), &o));
	PG_RETURN_TEXT_P(cstring_to_text(psprintf("%s owner_moved=%d outside=%d", unpack_sql_state(o & ~1), o & 1,
											  before != CurrentResourceOwner || cxt != CurrentMemoryContext)));
}
F(left_open) { ENTER(rt_left_open()); PG_RETURN_INT32(GetCurrentTransactionNestLevel()); }
F(dropped_inside) { ENTER(rt_dropped_inside()); PG_RETURN_INT32(0); }
F(trap_inside) { ENTER(rt_trap_inside(PG_GETARG_INT32(0))); PG_RETURN_INT32(0); }
F(commit_then_trap) { ENTER(rt_commit_then_trap(PG_GETARG_INT32(0))); PG_RETURN_VOID(); }

/* 1 if the lock was still held when Blood's cleanup ran. */
static int32 held;
F(under_lock) { ENTER(rt_under_lock(&held)); PG_RETURN_INT32(0); }
F(was_held) { PG_RETURN_INT32(held); }
