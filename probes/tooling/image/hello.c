#include "postgres.h"
#include "fmgr.h"
PG_MODULE_MAGIC;
PG_FUNCTION_INFO_V1(pgood_hello); Datum pgood_hello(PG_FUNCTION_ARGS) { PG_RETURN_INT32(42); }
