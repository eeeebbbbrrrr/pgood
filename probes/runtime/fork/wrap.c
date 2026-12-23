#include "state.h"
extern int32 rt_run(const uint8 *, size_t, int32 *), rt_trap(uint64);
/* All of this happens in the postmaster, when the library is preloaded. */
static uint64 pm_state;
static int	pm_pid, pm_trap, pm_level = -1;
static bool pm_aborted;

void
_PG_init(void)
{
	PgoodFrame	f;
	int32		o;

	if (!process_shared_preload_libraries_in_progress)
		return;
	pm_pid = MyProcPid;
	pm_state = state_in(TopMemoryContext);
	add_to(pm_state, 1);
	pgood_enter(&f);
	rt_trap(9);
	pm_trap = blood_last_trap_code();
	rt_run((const uint8 *) "x", 1, &o);	/* a guarded call fails: SPI needs a transaction */
	pm_aborted = f.aborted;
	pm_level = f.abort_level;
	f.aborted = false;
	pgood_leave(&f, 0);
}
F(add) { PG_RETURN_INT64(add_to(pm_state, PG_GETARG_INT32(0))); }
F(run) { int32 o = 0; ENTER(rt_run(BYTES(0), &o)); PG_RETURN_INT32(o); }
F(trap) { ENTER((rt_trap(PG_GETARG_INT32(0)), 0)); PG_RETURN_INT32(0); }
F(postmaster) { PG_RETURN_TEXT_P(cstring_to_text(psprintf("preloaded=%d trapped=%d aborted=%d level=%d", pm_pid != 0 && pm_pid != MyProcPid, pm_trap != 0, pm_aborted, pm_level))); }
