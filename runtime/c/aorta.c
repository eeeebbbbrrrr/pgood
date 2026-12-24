#include "aorta.h"
#include "access/htup_details.h"
#include <dlfcn.h>

AortaCall  *aorta_call;
uint64		aorta_slot[3];
uint64		pgsys_session;
extern void aorta_trapped(int32 code, const uint8 *msg, size_t len);	/* Blood */

/* Called in PG_CATCH. The error becomes a value in a context of its own; the frames above keep running. */
pg_noinline ErrorData *
aorta_catch(MemoryContext cxt)
{
	static ErrorData lost = {.elevel = ERROR, .output_to_server = true, .output_to_client = true, .message = "error detail was lost while the error was being saved"};
	ErrorData  *volatile e = &lost;

	lost.sqlerrcode = geterrcode();
	PG_TRY();					/* copying allocates, and our own handler is gone: this would jump over Blood */
	{
		MemoryContextSwitchTo(AllocSetContextCreate(ErrorContext, "aorta error", ALLOCSET_SMALL_SIZES));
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
	AortaCall  *c = aorta_call;
	static ErrorData twice = {.elevel = ERROR, .sqlerrcode = ERRCODE_INTERNAL_ERROR, .output_to_server = true, .output_to_client = true, .message = "Blood trapped, and again while that was reported"};

	if (!c->trapped)
	{
		c->trapped = true;
		aorta_trapped(code, (const uint8 *) msg, strlen(msg));
	}
	else if (!c->error)			/* it trapped as well */
		c->error = &twice;
	if (c->back)
		siglongjmp(*c->back, 1);
	aorta_raise();
}

/* Blood has returned, so no Blood frame is left to jump over. */
pg_noinline void
aorta_raise(void)
{
	ErrorData  *e = aorta_call->error;

	aorta_call = aorta_call->outer;
	if (e->assoc_context)		/* freed with the copy that ReThrowError makes */
		MemoryContextSetParent(e->assoc_context, ErrorContext);
	ReThrowError(e);
}

/* The glue has the name. This is for a library without glue, as our own tests make them. */
const char	aorta_library[] __attribute__((weak)) = "";

/* Opens a composite. From 15.20, 16.16, 17.12, 18.7 and 19.0 on, DatumGetHeapTupleHeader is a function, which also marks a row
 * from before that release, so that heap_deform_tuple checks it against its type. A library that needed the function would not
 * load on an older minor, so the server is asked for it. Without it, this does what the macro did. */
ErrorData *
aorta_open_row(Datum d, uint64 *r)
{
	static HeapTupleHeader (*open) (Datum) = NULL;
	static bool asked = false;

	if (!asked)
		open = (HeapTupleHeader (*) (Datum)) dlsym(RTLD_DEFAULT, "DatumGetHeapTupleHeader");
	asked = true;
	AORTA_WRAP(*r = open ? (uint64) open(d) : (uint64) PG_DETOAST_DATUM(d));
}
