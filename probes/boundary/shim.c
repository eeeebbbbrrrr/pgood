/* Hand-written stand-in for what PGOOD would generate. */
#include "postgres.h"
#include "fmgr.h"
#include "miscadmin.h"
#include "utils/fmgrprotos.h"
#include "utils/memutils.h"

PG_MODULE_MAGIC;

extern int32 pp_add_body(int32 a, int32 b, int32 *out);
extern int32 pp_trap_body(uint64 i);
extern int32 pp_globals_body(uint64 *ctx);
extern int32 blood_last_trap_code(void);
extern const char *blood_last_trap_msg(void);

static ErrorData *saved;
static int64 defers;

void pp_note_defer(void) { defers++; }

/* Inner guard: Postgres may longjmp to here, never past it into Blood. */
int32
pp_shim_int4pl(int32 a, int32 b, int32 *out)
{
	MemoryContext cxt = CurrentMemoryContext;
	volatile int32 rc = 0;

	PG_TRY();
	{
		*out = DatumGetInt32(DirectFunctionCall2(int4pl, Int32GetDatum(a), Int32GetDatum(b)));
	}
	PG_CATCH();
	{
		MemoryContextSwitchTo(cxt);
		saved = CopyErrorData();
		FlushErrorState();
		rc = -1;
	}
	PG_END_TRY();
	return rc;
}

/* Outer wrapper: Blood has returned before anything is thrown. */
static void
finish(int32 rc)
{
	if (blood_last_trap_code() != 0)
		ereport(ERROR, (errcode(ERRCODE_INTERNAL_ERROR),
						errmsg("Blood trap: %s", blood_last_trap_msg())));
	if (rc < 0)
		ReThrowError(saved);
}

PG_FUNCTION_INFO_V1(pp_add);
Datum pp_add(PG_FUNCTION_ARGS)
{
	int32 out = 0;
	finish(pp_add_body(PG_GETARG_INT32(0), PG_GETARG_INT32(1), &out));
	PG_RETURN_INT32(out);
}

PG_FUNCTION_INFO_V1(pp_trap);
Datum pp_trap(PG_FUNCTION_ARGS)
{
	int32 r = pp_trap_body((uint64) PG_GETARG_INT32(0));
	finish(0);
	PG_RETURN_INT32(r);
}

PG_FUNCTION_INFO_V1(pp_globals);
Datum pp_globals(PG_FUNCTION_ARGS)
{
	uint64 ctx = 0;
	int32 wm = pp_globals_body(&ctx);
	finish(0);
	PG_RETURN_BOOL(wm == work_mem && ctx == (uint64) CurrentMemoryContext);
}

PG_FUNCTION_INFO_V1(pp_defers);
Datum pp_defers(PG_FUNCTION_ARGS) { PG_RETURN_INT64(defers); }
