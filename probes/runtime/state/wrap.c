#include "state.h"
/* One state per call site, in the function's own context. */
F(state)
{
	uint64	   *slot = fcinfo->flinfo->fn_extra;

	if (!slot)
	{
		slot = MemoryContextAlloc(fcinfo->flinfo->fn_mcxt, sizeof *slot);
		*slot = state_in(fcinfo->flinfo->fn_mcxt);
		fcinfo->flinfo->fn_extra = slot;
	}
	PG_RETURN_INT64(add_to(*slot, PG_GETARG_INT32(0)));
}
/* What a call after a trap finds: the same box, used again in the same backend. */
F(reuse)
{
	MemoryContext c = AllocSetContextCreate(CurrentMemoryContext, "probe", ALLOCSET_SMALL_SIZES);
	uint64		h = state_in(c);
	int64		before = add_to(h, 1),
				after;
	int			trap;

	rt_state_add(h, 9);
	trap = blood_last_trap_code();
	after = rt_state_add(h, 1);
	MemoryContextDelete(c);
	PG_RETURN_TEXT_P(cstring_to_text(psprintf("before=%lld trapped=%d after=%lld", (long long) before, trap != 0, (long long) after)));
}
F(counts) { PG_RETURN_TEXT_P(cstring_to_text(psprintf("made=%d dropped=%d stranded=%d", made, dropped, stranded))); }
