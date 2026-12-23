/* Test material: a C function that fails with a subtransaction open, to compare a trap with. */
#include "postgres.h"
#include "fmgr.h"
#include "access/xact.h"
PG_FUNCTION_INFO_V1(c_open);
Datum
c_open(PG_FUNCTION_ARGS)
{
	BeginInternalSubTransaction(NULL);
	elog(ERROR, "C failed");
}
