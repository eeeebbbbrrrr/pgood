/* Fixes for the review's findings (docs/plan/90-review.md), each with the behavior it replaces. */
#include "postgres.h"
#include "executor/executor.h"
#include "fmgr.h"
#include "miscadmin.h"
#include "utils/builtins.h"
#include "utils/memutils.h"
PG_MODULE_MAGIC;

/* what a guarded shim does when Postgres throws inside it */
static int
caught(MemoryContext keep)
{
	int			state = 0;

	PG_TRY();
	{
		ereport(ERROR, (errcode(ERRCODE_UNDEFINED_TABLE), errmsg("inner")));
	}
	PG_CATCH();
	{
		state = geterrcode();
		MemoryContextSwitchTo(keep);
		(void) CopyErrorData();
		FlushErrorState();
	}
	PG_END_TRY();
	return state;
}

/* C3: a body that runs while an error is in flight */
PG_FUNCTION_INFO_V1(finally_hook);
Datum
finally_hook(PG_FUNCTION_ARGS)
{
	MemoryContext before = CurrentMemoryContext;
	bool		fixed = PG_GETARG_BOOL(0);
	ErrorData  *volatile saved = NULL;

	if (!fixed)					/* V1: the body runs with the error still in flight */
	{
		PG_TRY();
		{
			ereport(ERROR, (errcode(ERRCODE_DIVISION_BY_ZERO), errmsg("original")));
		}
		PG_FINALLY();
		{
			MemoryContextSwitchTo(before);
			caught(before);
		}
		PG_END_TRY();
	}
	PG_TRY();
	{
		ereport(ERROR, (errcode(ERRCODE_DIVISION_BY_ZERO), errmsg("original")));
	}
	PG_CATCH();
	{
		MemoryContextSwitchTo(before);
		saved = CopyErrorData();
		FlushErrorState();
	}
	PG_END_TRY();
	Assert(CurrentMemoryContext != ErrorContext);
	caught(before);				/* the Blood body: catches an error of its own */
	if (saved)
		ReThrowError(saved);
	PG_RETURN_NULL();
}

static char logbuf[256];
static int	nlog;
static emit_log_hook_type prev_log;
static MemoryContext hook_cxt;
static bool in_hook;
static void
log_hook_guarded(ErrorData *e)	/* V2: a guarded call flushes the message being reported */
{
	if (in_hook || e->elevel != WARNING)
		return;
	in_hook = true;
	caught(hook_cxt);
	in_hook = false;
}
static void
log_hook(ErrorData *e)			/* nothrow operations and a fixed buffer only */
{
	if (e->elevel == WARNING)
	{
		strlcpy(logbuf, e->message ? e->message : "", sizeof logbuf);
		nlog++;
	}
	if (prev_log)
		prev_log(e);
}
PG_FUNCTION_INFO_V1(log_messages);
Datum
log_messages(PG_FUNCTION_ARGS)
{
	prev_log = emit_log_hook;
	hook_cxt = CurrentMemoryContext;
	emit_log_hook = PG_GETARG_BOOL(0) ? log_hook : log_hook_guarded;
	elog(WARNING, "first");
	elog(WARNING, "second");
	emit_log_hook = prev_log;
	PG_RETURN_INT32(strcmp(logbuf, "second") == 0 ? nlog : -1);
}

/* C4: Kept<T> with a generation retired by a reset callback */
typedef struct Gen
{
	MemoryContextCallback cb;
	struct Gen *next;
	MemoryContext cxt;
	uint64		id;
} Gen;
static Gen *gens;
static uint64 next_gen;
static void
retire(void *arg)
{
	for (Gen **p = &gens; *p; p = &(*p)->next)
		if (*p == arg)
		{
			*p = (*p)->next;
			return;
		}
}
static uint64
gen_of(MemoryContext c, bool make)
{
	Gen		   *g;

	for (g = gens; g; g = g->next)
		if (g->cxt == c)
			return g->id;
	if (!make)
		return 0;
	g = MemoryContextAlloc(c, sizeof *g);
	g->cxt = c;
	g->id = ++next_gen;
	g->cb.func = retire;
	g->cb.arg = g;
	MemoryContextRegisterResetCallback(c, &g->cb);
	g->next = gens;
	gens = g;
	return g->id;
}
PG_FUNCTION_INFO_V1(kept);
Datum
kept(PG_FUNCTION_ARGS)
{
	MemoryContext a = AllocSetContextCreate(TopMemoryContext, "a", ALLOCSET_DEFAULT_SIZES),
				b;
	uint64		g = gen_of(a, true);
	bool		live = gen_of(a, false) == g,
				reset,
				reused,
				same;

	MemoryContextReset(a);
	reset = gen_of(a, false) == g;
	g = gen_of(a, true);
	MemoryContextDelete(a);
	b = AllocSetContextCreate(TopMemoryContext, "b", ALLOCSET_DEFAULT_SIZES);
	same = a == b;
	(void) gen_of(b, true);
	reused = gen_of(b, false) == g;
	MemoryContextDelete(b);
	PG_RETURN_TEXT_P(cstring_to_text(psprintf("live=%d after_reset=%d same_address=%d after_reuse=%d left=%d",
											  live, reset, same, reused, gens != NULL)));
}

/* M3: nesting depth kept by the wrapper */
static int	depth_plain,
			depth_finally;
static ExecutorStart_hook_type prev_start;
static ExecutorEnd_hook_type prev_end;
static ExecutorFinish_hook_type prev_finish;
static void
finish_hook(QueryDesc *q)
{
	if (prev_finish)
		prev_finish(q);
	else
		standard_ExecutorFinish(q);
}
#if PG_VERSION_NUM >= 180000
#define RUN_ARGS QueryDesc *q, ScanDirection d, uint64 n
#define RUN_CALL q, d, n
#else
#define RUN_ARGS QueryDesc *q, ScanDirection d, uint64 n, bool once
#define RUN_CALL q, d, n, once
#endif
static ExecutorRun_hook_type prev_run;
static void
run_hook(RUN_ARGS)
{
	depth_plain++;
	depth_finally++;
	PG_TRY();
	{
		if (prev_run)
			prev_run(RUN_CALL);
		else
			standard_ExecutorRun(RUN_CALL);
	}
	PG_FINALLY();
	{
		depth_finally--;
	}
	PG_END_TRY();
	depth_plain--;
}
PG_FUNCTION_INFO_V1(depth_on);
Datum
depth_on(PG_FUNCTION_ARGS)
{
	(void) finish_hook; (void) prev_start; (void) prev_end;
	prev_run = ExecutorRun_hook;
	ExecutorRun_hook = run_hook;
	PG_RETURN_VOID();
}
PG_FUNCTION_INFO_V1(depths);
Datum
depths(PG_FUNCTION_ARGS)
{
	PG_RETURN_TEXT_P(cstring_to_text(psprintf("plain=%d finally=%d", depth_plain, depth_finally)));
}
