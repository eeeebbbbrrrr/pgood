/* The frame of docs/plan/02-runtime-safety.md, section 2. Every PGOOD extension would link a copy. */
#include "postgres.h"
#include "access/xact.h"
#include "executor/spi.h"
#include "fmgr.h"
#include "miscadmin.h"
#include "storage/proc.h"
#include "utils/builtins.h"
#include "utils/memutils.h"
#include "utils/resowner.h"
#include "utils/timestamp.h"

#if PG_VERSION_NUM >= 170000
#define PGOOD_LXID (MyProc ? MyProc->vxid.lxid : InvalidLocalTransactionId)
#else
#define PGOOD_LXID (MyProc ? MyProc->lxid : InvalidLocalTransactionId)
#endif
#define PGOOD_SAVED 4
/* After a cancel, Blood is told to trap when it ignored this many refusals, or fewer over a second. */
#define PGOOD_PATIENCE 1000
#define PGOOD_PATIENCE_SLOW 10

typedef struct PgoodSaved
{
	uint64		id;				/* never reused within a backend */
	int			sqlstate;		/* valid even when edata is NULL */
	bool		own;			/* raised by Blood, not by Postgres */
	ErrorData  *edata;			/* in cxt, or NULL if saving failed */
	MemoryContext cxt;			/* child of error_cxt, reset when the slot is reused */
} PgoodSaved;

typedef struct PgoodSub
{
	struct PgoodSub *prev;
	int			level;
	MemoryContext cxt;
	ResourceOwner owner;
	bool		had_slot;		/* a replication slot was already acquired */
} PgoodSub;

typedef struct PgoodFrame
{
	struct PgoodFrame *prev;
	MemoryContext entry_cxt,
				error_cxt;
	ResourceOwner owner;
	LocalTransactionId lxid;
	int			nest_level;
	bool		aborted;
	int			abort_level;	/* meaningful only when aborted; 0 is legal */
	bool		abort_sticky;	/* a cancel: subxact does not clear it */
	TimestampTz abort_time;		/* when that was */
	uint32		refused;		/* calls refused since then */
	uint64		abort_id;
	uint64		ret_id;			/* the error Blood returned */
	int			ret_state;
	uint32		nsaved;
	PgoodSub   *subs;
	PgoodSaved	saved[PGOOD_SAVED];
} PgoodFrame;

extern PgoodFrame *pgood_top;
extern void pgood_catch(PgoodFrame *f, MemoryContext cxt, ResourceOwner owner, uint32 holdoff, uint32 cancel_holdoff);
extern int32 pgood_refuse(PgoodFrame *f);
extern void pgood_leave_slow(PgoodFrame *f, int32 rc, bool trapped);
extern int32 blood_last_trap_code(void);
extern const char *blood_last_trap_msg(void);

/* Probe only: controls turn one rule off by name and show what it prevents. */
extern char pgood_broken[32];
#define BROKEN(rule) unlikely(strcmp(pgood_broken, rule) == 0)

/* A shim that can end the transaction or subtransaction it runs in passes no owner: the old one may be freed. */
#define PGOOD_TRY_(allow_aborted, owner_) \
	PgoodFrame *const _f = pgood_top; \
	MemoryContext const _cxt = CurrentMemoryContext; \
	ResourceOwner const _o = (owner_); \
	const uint32 _h = InterruptHoldoffCount, _q = QueryCancelHoldoffCount; \
	volatile int32 _rc = 0; \
	if (unlikely(_f->aborted) && !(allow_aborted)) return pgood_refuse(_f); \
	PG_TRY();
#define PGOOD_TRY() PGOOD_TRY_(false, CurrentResourceOwner)
#define PGOOD_TRY_CLEANUP() PGOOD_TRY_(true, CurrentResourceOwner)
#define PGOOD_TRY_XACT() PGOOD_TRY_(false, NULL)
#define PGOOD_TRY_XACT_CLEANUP() PGOOD_TRY_(true, NULL)
#define PGOOD_END() \
	PG_CATCH(); { pgood_catch(_f, _cxt, _o, _h, _q); _rc = 1; } PG_END_TRY(); \
	return _rc

static inline void
pgood_enter(PgoodFrame *f)
{
	Assert(CurrentMemoryContext != ErrorContext);
	check_stack_depth();
	f->prev = pgood_top;
	f->entry_cxt = CurrentMemoryContext;
	f->error_cxt = NULL;
	f->owner = CurrentResourceOwner;
	f->lxid = PGOOD_LXID;
	f->nest_level = GetCurrentTransactionNestLevel();
	f->aborted = false;
	f->abort_sticky = false;
	f->refused = 0;
	f->ret_id = 0;
	f->nsaved = 0;				/* saved[] is not cleared */
	f->subs = NULL;
	pgood_top = f;
}

static inline void
pgood_leave(PgoodFrame *f, int32 rc)
{
	bool		trapped = blood_last_trap_code() != 0;

	if (likely(!trapped && rc == 0 && !f->aborted && f->nsaved == 0))
	{
		pgood_top = f->prev;
		MemoryContextSwitchTo(f->entry_cxt);
		return;
	}
	pgood_leave_slow(f, rc, trapped);
}

/* A SQL function named n whose Blood body is CALL, an expression that returns the status. */
#define F(n) PG_FUNCTION_INFO_V1(n); Datum n(PG_FUNCTION_ARGS)
#define ENTER(CALL) do { PgoodFrame _fr; int32 _r; pgood_enter(&_fr); _r = (CALL); pgood_leave(&_fr, _r); } while (0)
#define BYTES(i) (const uint8 *) VARDATA_ANY(PG_GETARG_TEXT_PP(i)), VARSIZE_ANY_EXHDR(PG_GETARG_TEXT_PP(i))
