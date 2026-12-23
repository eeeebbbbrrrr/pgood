/* A box tied to a memory context: the context's reset callback drops it. */
#include "frame.h"
extern uint64 rt_state_new(uint64 cxt);
extern int64 rt_state_add(uint64 h, int32 x);
extern int32 rt_state_drop(uint64 h);

static int	made, dropped, stranded;
typedef struct Bound { MemoryContextCallback cb; uint64 h; } Bound;

static void
bound_drop(void *arg)
{
	PgoodFrame	f;
	int			ok = 0;

	pgood_enter(&f);
	ok = rt_state_drop(((Bound *) arg)->h);
	if (blood_last_trap_code() == 0 && ok) dropped++; else stranded++;
	pgood_top = f.prev;			/* a callback must not throw */
}
int32
rt_bind(uint64 cxt, uint64 h)
{
	PGOOD_TRY();
	{
		Bound	   *b = MemoryContextAlloc((MemoryContext) cxt, sizeof *b);

		b->h = h;
		b->cb.func = bound_drop;
		b->cb.arg = b;
		MemoryContextRegisterResetCallback((MemoryContext) cxt, &b->cb);
		made++;
	}
	PGOOD_END();
}
static uint64
state_in(MemoryContext cxt)
{
	uint64		h = 0;

	ENTER((h = rt_state_new((uint64) cxt), h == 0));
	return h;
}
static int64
add_to(uint64 h, int32 x)
{
	int64		r = 0;

	ENTER((r = rt_state_add(h, x), 0));
	return r;
}
