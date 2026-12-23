#include "postgres.h"
#include "fmgr.h"
PG_MODULE_MAGIC;
extern int32 tiny_twice(int32), blood_last_trap_code(void);
extern const char *blood_last_trap_msg(void);
PG_FUNCTION_INFO_V1(tiny); Datum tiny(PG_FUNCTION_ARGS) { int32 r = tiny_twice(PG_GETARG_INT32(0));
	if (blood_last_trap_code() != 0) ereport(ERROR, (errmsg("%s", blood_last_trap_msg()))); PG_RETURN_INT32(r); }
