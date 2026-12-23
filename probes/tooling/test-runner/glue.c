/* Stand-in for generated wrappers: Blood returns first, then a trap becomes an ERROR. */
#include "postgres.h"
#include "fmgr.h"
#include <signal.h>
#include <unistd.h>
PG_MODULE_MAGIC;
extern int32 blood_last_trap_code(void);
extern const char *blood_last_trap_msg(void);
extern void t_true(int64), t_false(int64);
static void finish(void) { if (blood_last_trap_code() != 0) ereport(ERROR, (errcode(ERRCODE_INTERNAL_ERROR), errmsg("%s", blood_last_trap_msg()))); }
PG_FUNCTION_INFO_V1(holds); Datum holds(PG_FUNCTION_ARGS) { t_true(PG_GETARG_INT64(0)); finish(); PG_RETURN_VOID(); }
PG_FUNCTION_INFO_V1(fails); Datum fails(PG_FUNCTION_ARGS) { t_false(PG_GETARG_INT64(0)); finish(); PG_RETURN_VOID(); }
PG_FUNCTION_INFO_V1(dies);  Datum dies(PG_FUNCTION_ARGS)  { kill(getpid(), SIGKILL); pause(); PG_RETURN_VOID(); }
