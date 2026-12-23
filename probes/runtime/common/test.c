/* Test material, written by hand: Postgres code that fails, and memory for the probes. Not part of PGOOD. */
#include "postgres.h"

char		probe_broken[32];	/* the rule that a control turns off */
int64		probe_counts[8];

#undef CopyErrorData			/* pgood.c is compiled to call probe_copy instead */
extern ErrorData *probe_copy(void);
ErrorData *
probe_copy(void)
{
	if (strcmp(probe_broken, "fail-while-saving") == 0)
		elog(ERROR, "simulated failure while copying");
	return CopyErrorData();
}
void probe_fail(void) { elog(ERROR, "cleanup failed too"); }
