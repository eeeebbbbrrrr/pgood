/* Test material: what is called, a bare C function to compare with, and a loop to call from. */
#include "postgres.h"
#include "fmgr.h"

int32 add1(int32 x) { if (x == PG_INT32_MAX) elog(ERROR, "overflow"); return x + 1; }
int32 add1_plain(int32 x) { return add1(x); }

PG_FUNCTION_INFO_V1(bare);
Datum bare(PG_FUNCTION_ARGS) { PG_RETURN_INT32(PG_GETARG_INT32(0)); }

/* Calls a function n times the way the executor does, without the rest of the executor. */
PG_FUNCTION_INFO_V1(drive);
Datum
drive(PG_FUNCTION_ARGS)
{
	FmgrInfo	fi;
	int64		n = PG_GETARG_INT64(1),
				sum = 0;

	fmgr_info(PG_GETARG_OID(0), &fi);
	while (n-- > 0)
		sum += DatumGetInt32(FunctionCall1(&fi, Int32GetDatum(1)));
	PG_RETURN_INT64(sum);
}
