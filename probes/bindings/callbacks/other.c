/* Test material: another extension on the same two hooks, written the way C extensions are. It counts the calls that it
 * sees, and the errors that pass through it, and can raise an error itself. */
#include "postgres.h"
#include "executor/executor.h"
#include "fmgr.h"
#include "optimizer/planner.h"
#include "portability/instr_time.h"

PG_MODULE_MAGIC;
void		_PG_init(void);

#define NOTHING 12345			/* flags that the last hook of a measured chain does not hand on */
static ExecutorStart_hook_type prev_start;
static planner_hook_type prev_planner;
static int	fail_before, fail_after, calls, passed;

static void
start(QueryDesc *q, int flags)
{
	if (flags == NOTHING)
		return;
	calls++;
	if (fail_before)
	{
		fail_before = 0;
		elog(ERROR, "the other extension failed first");
	}
	PG_TRY();
	{
		if (prev_start)
			prev_start(q, flags);
		else
			standard_ExecutorStart(q, flags);
	}
	PG_CATCH();
	{
		passed++;
		PG_RE_THROW();
	}
	PG_END_TRY();
	if (fail_after)
	{
		fail_after = 0;
		elog(ERROR, "the other extension failed last");
	}
}

/* From 19 on the planner has one more parameter. */
#if PG_VERSION_NUM >= 190000
#define MORE_PARAMETERS , struct ExplainState *es
#define MORE , es
#else
#define MORE_PARAMETERS
#define MORE
#endif

static PlannedStmt *
plan(Query *q, const char *text, int options, ParamListInfo bound MORE_PARAMETERS)
{
	calls += 1000;
	return prev_planner ? prev_planner(q, text, options, bound MORE) : standard_planner(q, text, options, bound MORE);
}

void
_PG_init(void)
{
	prev_start = ExecutorStart_hook;
	ExecutorStart_hook = start;
	prev_planner = planner_hook;
	planner_hook = plan;
}

PG_FUNCTION_INFO_V1(other_fail);
Datum
other_fail(PG_FUNCTION_ARGS)
{
	fail_before = PG_GETARG_INT32(0) == 1;
	fail_after = PG_GETARG_INT32(0) == 2;
	calls = passed = 0;
	PG_RETURN_VOID();
}

PG_FUNCTION_INFO_V1(other_seen);
Datum
other_seen(PG_FUNCTION_ARGS)
{
	PG_RETURN_INT32(PG_GETARG_BOOL(0) ? passed : calls);
}

/* Nanoseconds for one call of the chain that is in place. */
PG_FUNCTION_INFO_V1(chain_ns);
Datum
chain_ns(PG_FUNCTION_ARGS)
{
	int			n = PG_GETARG_INT32(0);
	instr_time	from, to;

	INSTR_TIME_SET_CURRENT(from);
	for (int i = 0; i < n; i++)
		ExecutorStart_hook(NULL, NOTHING);
	INSTR_TIME_SET_CURRENT(to);
	INSTR_TIME_SUBTRACT(to, from);
	PG_RETURN_FLOAT8(INSTR_TIME_GET_DOUBLE(to) * 1e9 / n);
}
