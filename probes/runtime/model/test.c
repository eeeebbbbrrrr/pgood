/* Test material: memory for the script, an error that looks like a cancel, and a way from C into Blood again. */
#include "postgres.h"
#include "fmgr.h"
char		probe_script[256], probe_said[1024], probe_rule[32];
extern Datum play(PG_FUNCTION_ARGS);
void probe_cancel(void) { ereport(ERROR, (errcode(ERRCODE_QUERY_CANCELED), errmsg("canceled"))); }
void probe_call(void) { DirectFunctionCall1(play, (Datum) 0); }
