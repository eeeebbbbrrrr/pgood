#include "pgood.h"

PgoodCall  *pgood_call;
uint64		pgood_slot[2];
extern const char *blood_last_trap_msg(void);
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

/* After a trap, Blood decides what error it is. The frames that would have cleaned up are gone. */
pg_noinline void
pgood_trap(void)
{
	int32		code = blood_last_trap_code();
	char		msg[1024];		/* entering Blood clears its own copy */

	if (!code)
		return;
	strlcpy(msg, blood_last_trap_msg(), sizeof msg);
	pgood_trapped(code, (uint8 *) msg, strlen(msg));
	if (!pgood_call->error)		/* it trapped as well */
	{
		static ErrorData twice = {.elevel = ERROR, .sqlerrcode = ERRCODE_INTERNAL_ERROR, .output_to_server = true, .output_to_client = true, .message = "Blood trapped, and again while that was reported"};

		pgood_call->error = &twice;
	}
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
