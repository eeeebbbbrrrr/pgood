#include "frame.h"
#include "executor/executor.h"
#include "foreign/fdwapi.h"
#include "optimizer/pathnode.h"
#include "optimizer/planmain.h"
#include "optimizer/restrictinfo.h"
#include "pgstat.h"
#include "postmaster/bgworker.h"
#include "postmaster/interrupt.h"
#include "storage/ipc.h"
#include "storage/latch.h"
#include "storage/lwlock.h"
#include "storage/shmem.h"
#include "tcop/tcopprot.h"
#include "utils/wait_event.h"
PG_MODULE_MAGIC;

typedef struct { uint64 hits; int64 last; } Counters;
static Counters *counters;
static LWLock *lock;
static int	mode;
static bool drop_at_end;		/* on: a negative control */
static ExecutorStart_hook_type prev_start;
static shmem_request_hook_type prev_request;
static shmem_startup_hook_type prev_startup;

/* ---- shims */
int32 sh_mode(void) { return mode; }
int32 sh_boom(void) { GUARD(ereport(ERROR, (errcode(ERRCODE_DIVISION_BY_ZERO), errmsg("boom")))); }
void sh_log(const uint8 *s, size_t n) { elog(LOG, "%.*s", (int) n, (const char *) s); }
static void chain(QueryDesc *q, int flags) { if (prev_start) prev_start(q, flags); else standard_ExecutorStart(q, flags); }
int32 sh_call_chain(uint64 q, int32 flags) { GUARD(chain((QueryDesc *) q, flags)); }
int32 sh_lock(Counters **p) { GUARD({ LWLockAcquire(lock, LW_EXCLUSIVE); *p = counters; }); }
void sh_unlock(void) { LWLockRelease(lock); }
int32 sh_xact_begin(void) { GUARD({ StartTransactionCommand(); PushActiveSnapshot(GetTransactionSnapshot()); MemoryContextSwitchTo(CurTransactionContext); }); }
int32 sh_xact_commit(void) { GUARD({ PopActiveSnapshot(); CommitTransactionCommand(); MemoryContextSwitchTo(f_->cxt); }); }
void sh_xact_abort(void)
{
	AbortCurrentTransaction(); MemoryContextSwitchTo(top->cxt);
	top->aborted = false; top->err = NULL; top->own = NULL;
	if (top->err_cxt) MemoryContextReset(top->err_cxt);
}
int32 sh_exec(const uint8 *s, size_t n) { GUARD({ SPI_connect(); SPI_execute(pnstrdup((const char *) s, n), false, 0); SPI_finish(); }); }
int32 sh_wait(int64 ms, bool *stop)
{
	GUARD({
		if (!ShutdownRequestPending) WaitLatch(MyLatch, WL_LATCH_SET | WL_TIMEOUT | WL_EXIT_ON_PM_DEATH, ms, PG_WAIT_EXTENSION);
		ResetLatch(MyLatch); CHECK_FOR_INTERRUPTS(); *stop = ShutdownRequestPending;
	});
}

/* ---- the hook and the lock */
extern int32 x_start(uint64, int32), x_bump(int32, int64 *), x_worker(int32), x_scan_next(uint64, bool *, int64 *);
extern uint64 x_scan_new(int64);
extern bool x_scan_drop(uint64);
static void start_hook(QueryDesc *q, int flags) { ENTRY(x_start((uint64) q, flags)); }
PG_FUNCTION_INFO_V1(bump);
Datum bump(PG_FUNCTION_ARGS) { int64 v = 0; ENTRY(x_bump(PG_GETARG_INT32(0), &v)); PG_RETURN_INT64(v); }
PG_FUNCTION_INFO_V1(holdoff);
Datum holdoff(PG_FUNCTION_ARGS) { PG_RETURN_INT64((int64) InterruptHoldoffCount); }

/* ---- the foreign data wrapper: ten rows, state freed by a memory context callback */
typedef struct { MemoryContextCallback cb; uint64 h; } Holder;
static int64 live;
PG_FUNCTION_INFO_V1(live_states);
Datum live_states(PG_FUNCTION_ARGS) { PG_RETURN_INT64(live); }
static void drop_state(void *a)
{ Holder *p = a; uint64 h = p->h; p->h = 0; if (h) { if (x_scan_drop(h)) live--; else elog(WARNING, "drop refused"); } }
static void fdw_size(PlannerInfo *r, RelOptInfo *b, Oid o) { b->rows = 10; }
static void fdw_paths(PlannerInfo *r, RelOptInfo *b, Oid o)
{
	add_path(b, (Path *) create_foreignscan_path(r, b, NULL, b->rows,
#if PG_VERSION_NUM >= 180000
		0,
#endif
		1, 100, NIL, NULL, NULL,
#if PG_VERSION_NUM >= 170000
		NIL,
#endif
		NIL));
}
static ForeignScan *fdw_plan(PlannerInfo *r, RelOptInfo *b, Oid o, ForeignPath *p, List *t, List *c, Plan *outer)
{ return make_foreignscan(t, extract_actual_clauses(c, false), b->relid, NIL, NIL, NIL, NIL, outer); }
static void fdw_begin(ForeignScanState *n, int eflags)
{
	MemoryContext q = n->ss.ps.state->es_query_cxt; Holder *p;
	if (eflags & EXEC_FLAG_EXPLAIN_ONLY) return;
	p = MemoryContextAllocZero(q, sizeof *p); p->cb.func = drop_state; p->cb.arg = p;
	if (!drop_at_end) MemoryContextRegisterResetCallback(q, &p->cb);
	p->h = x_scan_new(10); if (!p->h) elog(ERROR, "no room for the scan's state");
	live++; n->fdw_state = p;
}
static TupleTableSlot *fdw_next(ForeignScanState *n)
{
	Holder *p = n->fdw_state; TupleTableSlot *s = n->ss.ss_ScanTupleSlot; bool more = false; int64 v = 0;
	ENTRY(x_scan_next(p->h, &more, &v));
	ExecClearTuple(s);
	if (more) { s->tts_values[0] = Int64GetDatum(v); s->tts_isnull[0] = false; ExecStoreVirtualTuple(s); }
	return s;
}
static void fdw_rescan(ForeignScanState *n) { elog(ERROR, "no rescan"); }
static void fdw_end(ForeignScanState *n) { if (drop_at_end && n->fdw_state) drop_state(n->fdw_state); }
PG_FUNCTION_INFO_V1(fdw_handler);
Datum fdw_handler(PG_FUNCTION_ARGS)
{
	FdwRoutine *r = makeNode(FdwRoutine);
	r->GetForeignRelSize = fdw_size; r->GetForeignPaths = fdw_paths; r->GetForeignPlan = fdw_plan;
	r->BeginForeignScan = fdw_begin; r->IterateForeignScan = fdw_next; r->ReScanForeignScan = fdw_rescan; r->EndForeignScan = fdw_end;
	PG_RETURN_POINTER(r);
}

/* ---- the worker */
PGDLLEXPORT void worker_main(Datum arg);
void worker_main(Datum arg)
{
	pqsignal(SIGTERM, SignalHandlerForShutdownRequest);
	BackgroundWorkerUnblockSignals();
	BackgroundWorkerInitializeConnection("postgres", NULL, 0);
	elog(LOG, "worker %d started", DatumGetInt32(arg));
	ENTRY(x_worker(DatumGetInt32(arg)));
}
/* Starts a worker; restart < 0 means never again. */
PG_FUNCTION_INFO_V1(launch);
Datum launch(PG_FUNCTION_ARGS)
{
	BackgroundWorker w = {0}; BackgroundWorkerHandle *h; pid_t pid; int restart = PG_GETARG_INT32(1);
	w.bgw_flags = BGWORKER_SHMEM_ACCESS | BGWORKER_BACKEND_DATABASE_CONNECTION;
	w.bgw_start_time = BgWorkerStart_RecoveryFinished;
	w.bgw_restart_time = restart < 0 ? BGW_NEVER_RESTART : restart;
	snprintf(w.bgw_library_name, sizeof w.bgw_library_name, "%s", text_to_cstring(PG_GETARG_TEXT_PP(2)));
	strcpy(w.bgw_function_name, "worker_main");
	snprintf(w.bgw_name, sizeof w.bgw_name, "probe worker %d", PG_GETARG_INT32(0));
	w.bgw_main_arg = PG_GETARG_DATUM(0); w.bgw_notify_pid = MyProcPid;
	if (!RegisterDynamicBackgroundWorker(&w, &h)) elog(ERROR, "no worker slot");
	WaitForBackgroundWorkerStartup(h, &pid);
	if (restart < 0 && PG_GETARG_INT32(0) != 1) WaitForBackgroundWorkerShutdown(h);
	PG_RETURN_VOID();
}

static void request(void) { if (prev_request) prev_request(); RequestAddinShmemSpace(sizeof(Counters)); RequestNamedLWLockTranche("probe", 1); }
static void startup(void)
{
	bool found;
	if (prev_startup) prev_startup();
	LWLockAcquire(AddinShmemInitLock, LW_EXCLUSIVE);
	counters = ShmemInitStruct("probe", sizeof(Counters), &found);
	if (!found) memset(counters, 0, sizeof *counters);
	lock = &GetNamedLWLockTranche("probe")->lock;
	LWLockRelease(AddinShmemInitLock);
}
void _PG_init(void)
{
	DefineCustomIntVariable("probe.mode", "", "", &mode, 0, 0, 99, PGC_USERSET, 0, NULL, NULL, NULL);
	DefineCustomBoolVariable("probe.restore_holdoff", "", "", &restore_holdoff, true, PGC_USERSET, 0, NULL, NULL, NULL);
	DefineCustomBoolVariable("probe.top_abort", "", "", &top_abort, true, PGC_USERSET, 0, NULL, NULL, NULL);
	DefineCustomBoolVariable("probe.drop_at_end", "", "", &drop_at_end, false, PGC_USERSET, 0, NULL, NULL, NULL);
	prev_start = ExecutorStart_hook; ExecutorStart_hook = start_hook;
	prev_request = shmem_request_hook; shmem_request_hook = request;
	prev_startup = shmem_startup_hook; shmem_startup_hook = startup;
}
