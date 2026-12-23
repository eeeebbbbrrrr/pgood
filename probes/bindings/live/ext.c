/* The outer wrappers: Blood has returned before anything is thrown. */
#include "postgres.h"
#include "fmgr.h"
#include "miscadmin.h"
#include "nodes/makefuncs.h"
#include "storage/itemid.h"
#include "utils/resowner.h"
PG_MODULE_MAGIC;

extern int32 ext_columns(uint32 rel, int32 *out);
extern bool ext_nodes(uint64 var, uint64 itemid);
extern int32 ext_owner(uint32 seq);
extern int32 blood_last_trap_code(void);
extern const char *blood_last_trap_msg(void);

static ErrorData *saved;
static bool restore = true;		/* off for a control */

void
pgood_catch(MemoryContext cxt, ResourceOwner owner, uint32 holdoff, uint32 cancel_holdoff)
{
	MemoryContextSwitchTo(cxt);
	saved = CopyErrorData();
	FlushErrorState();
	if (owner && restore)
		CurrentResourceOwner = owner;
	InterruptHoldoffCount = holdoff;
	QueryCancelHoldoffCount = cancel_holdoff;
}

static void
finish(int32 rc)
{
	if (blood_last_trap_code() != 0)
		elog(ERROR, "Blood trap: %s", blood_last_trap_msg());
	if (rc != 0)
		ReThrowError(saved);
}

PG_FUNCTION_INFO_V1(columns);
Datum
columns(PG_FUNCTION_ARGS)
{
	int32 out = 0;

	finish(ext_columns(PG_GETARG_OID(0), &out));
	PG_RETURN_INT32(out);
}

PG_FUNCTION_INFO_V1(nodes);
Datum
nodes(PG_FUNCTION_ARGS)
{
	ItemIdData id;
	Var *v = makeVar(1, 7, 23, -1, 0, 0);
	bool ok;

	ItemIdSetNormal(&id, 8160, 42);
	ok = ext_nodes((uint64) v, (uint64) &id);
	finish(0);
	PG_RETURN_BOOL(ok && ItemIdGetLength(&id) == 99 && ItemIdGetOffset(&id) == 8160 && ItemIdIsNormal(&id));
}

/* 1 if nextval failed and the resource owner is the one from before, 2 if it is another. */
PG_FUNCTION_INFO_V1(owner_after_error);
Datum
owner_after_error(PG_FUNCTION_ARGS)
{
	ResourceOwner owner = CurrentResourceOwner;
	int32 r;

	restore = PG_GETARG_BOOL(1);
	r = ext_owner(PG_GETARG_OID(0));
	restore = true;
	CurrentResourceOwner = owner;
	finish(0);
	PG_RETURN_INT32(r);
}
