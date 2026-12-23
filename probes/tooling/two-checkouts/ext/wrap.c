#include "postgres.h"
#include "fmgr.h"
PG_MODULE_MAGIC;
extern int32 who_am_i(void);
PG_FUNCTION_INFO_V1(who); Datum who(PG_FUNCTION_ARGS) { PG_RETURN_INT32(who_am_i()); }
