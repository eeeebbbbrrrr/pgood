#include "pgood.h"

PgoodCall  *pgood_call;
uint64		pgood_slot[3];
uint64		pgsys_session;
extern void pgood_trapped(int32 code, const uint8 *msg, size_t len);	/* Blood */

/* Called in PG_CATCH. The error becomes a value in a context of its own; the frames above keep running. */
pg_noinline ErrorData *
pgood_catch(MemoryContext cxt)
{
	static ErrorData lost = {.elevel = ERROR, .output_to_server = true, .output_to_client = true, .message = "error detail was lost while the error was being saved"};
	ErrorData  *volatile e = &lost;

	lost.sqlerrcode = geterrcode();
	PG_TRY();					/* copying allocates, and our own handler is gone: this would jump over Blood */
	{
		MemoryContextSwitchTo(AllocSetContextCreate(ErrorContext, "pgood error", ALLOCSET_SMALL_SIZES));
		e = CopyErrorData();
		MemoryContextSetParent(e->assoc_context, TopMemoryContext);
	}
	PG_CATCH();
	{
	}
	PG_END_TRY();
	FlushErrorState();
	MemoryContextSwitchTo(cxt);
	return e;
}

/* Blood calls this on a trap, in place of returning. A Blood function says what error it is; then this leaves the entry
 * point. The frames that would have cleaned up are gone. No live Blood frame is jumped over: C that Blood calls has a
 * PG_TRY if it can enter Blood again. */
void
blood_host_trap(int32 code, const char *msg)
{
	PgoodCall  *c = pgood_call;
	static ErrorData twice = {.elevel = ERROR, .sqlerrcode = ERRCODE_INTERNAL_ERROR, .output_to_server = true, .output_to_client = true, .message = "Blood trapped, and again while that was reported"};

	if (!c->trapped)
	{
		c->trapped = true;
		pgood_trapped(code, (const uint8 *) msg, strlen(msg));
	}
	else if (!c->error)			/* it trapped as well */
		c->error = &twice;
	if (c->back)
		siglongjmp(*c->back, 1);
	pgood_raise();
}

/* Blood has returned, so no Blood frame is left to jump over. */
pg_noinline void
pgood_raise(void)
{
	ErrorData  *e = pgood_call->error;

	pgood_call = pgood_call->outer;
	if (e->assoc_context)		/* freed with the copy that ReThrowError makes */
		MemoryContextSetParent(e->assoc_context, ErrorContext);
	ReThrowError(e);
}
