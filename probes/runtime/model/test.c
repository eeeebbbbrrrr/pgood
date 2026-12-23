/* Test material: memory for the script, an error that looks like a cancel, ways from C into Blood again, and the last warning. */
#include "postgres.h"
#include "pgood.h"
char		probe_script[256], probe_said[1024], probe_rule[32], probe_warned[256];
int32		probe_warned_state;
extern Datum play(PG_FUNCTION_ARGS);
void probe_cancel(void) { ereport(ERROR, (errcode(ERRCODE_QUERY_CANCELED), errmsg("canceled"))); }
void probe_call(void) { DirectFunctionCall1(play, (Datum) 0); }
extern void entry_play(uint64 arg), log_play(uint64 arg);
void probe_callback(void) { entry_play(0); }
void probe_log(void) { PGOOD_LOG(log_play(0)); }
static void
keep_warning(ErrorData *e)
{
	if (e->elevel != WARNING) return;
	probe_warned_state = e->sqlerrcode;
	strlcpy(probe_warned, e->message, sizeof probe_warned);
}
void probe_watch(void) { emit_log_hook = keep_warning; }
