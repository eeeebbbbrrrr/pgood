/* Test material: a hook in C that does nothing but call the rest of the chain; with GUARDED it can also clean up. */
#include "postgres.h"
#include "executor/executor.h"
#include "fmgr.h"

PG_MODULE_MAGIC;
void		_PG_init(void);

static ExecutorStart_hook_type prev;

static void
start(QueryDesc *q, int flags)
{
#ifdef GUARDED
	PG_TRY();
#endif
	{
		if (prev)
			prev(q, flags);
		else
			standard_ExecutorStart(q, flags);
	}
#ifdef GUARDED
	PG_CATCH();
	{
		PG_RE_THROW();
	}
	PG_END_TRY();
#endif
}

void
_PG_init(void)
{
	prev = ExecutorStart_hook;
	ExecutorStart_hook = start;
}
