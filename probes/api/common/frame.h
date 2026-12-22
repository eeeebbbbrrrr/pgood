/* A small stand-in for 02's frames, shims and wrapper: enough for the API probes, and no more.
 * An entry calls enter(), then Blood, then leave(). A shim is one GUARD(..) around Postgres calls. */
#include "postgres.h"
#include "fmgr.h"
#include "miscadmin.h"
#include "access/xact.h"
#include "executor/spi.h"
#include "utils/builtins.h"
#include "utils/guc.h"
#include "utils/memutils.h"
#include "utils/resowner.h"
#include "utils/snapmgr.h"

extern int32 blood_last_trap_code(void);
extern const char *blood_last_trap_msg(void);

typedef struct Frame {
	struct Frame *prev;
	MemoryContext cxt, err_cxt;
	ResourceOwner owner;
	int			nest;
	bool		aborted;		/* a Postgres error happened and nothing has undone it */
	ErrorData  *err;			/* that error */
	char	   *own;			/* or the author's message */
} Frame;

static Frame *top;
static bool restore_holdoff = true;	/* off: a negative control */
static bool top_abort = true;		/* off: a negative control */

static MemoryContext err_cxt(Frame *f)
{
	if (!f->err_cxt) f->err_cxt = AllocSetContextCreate(f->cxt, "probe error", ALLOCSET_SMALL_SIZES);
	return f->err_cxt;
}

static void caught(Frame *f, MemoryContext cxt, uint32 holdoff, uint32 cancel_holdoff)
{
	top = f;
	MemoryContextSwitchTo(err_cxt(f));
	f->err = CopyErrorData();
	FlushErrorState();
	f->aborted = true;
	MemoryContextSwitchTo(cxt);
	if (restore_holdoff) { InterruptHoldoffCount = holdoff; QueryCancelHoldoffCount = cancel_holdoff; }
}

/* Runs the statements; returns 1 if Postgres raised, or if an earlier shim did. */
#define GUARD(...) \
	Frame *const f_ = top; MemoryContext const cxt_ = CurrentMemoryContext; \
	const uint32 h_ = InterruptHoldoffCount, q_ = QueryCancelHoldoffCount; volatile int32 rc_ = 0; \
	if (f_->aborted) return 1; \
	PG_TRY(); { __VA_ARGS__; } PG_CATCH(); { caught(f_, cxt_, h_, q_); rc_ = 1; } PG_END_TRY(); \
	return rc_

static void enter(Frame *f)
{
	check_stack_depth();
	memset(f, 0, sizeof *f);
	f->prev = top; f->cxt = CurrentMemoryContext; f->owner = CurrentResourceOwner;
	f->nest = GetCurrentTransactionNestLevel();
	top = f;
}

/* No Blood frame is live here, so raising is allowed. */
static void leave(Frame *f, int32 rc)
{
	char *trap = blood_last_trap_code() ? MemoryContextStrdup(f->cxt, blood_last_trap_msg()) : NULL;
	top = f->prev;
	MemoryContextSwitchTo(f->cxt);
	if (trap || rc || f->aborted) {
		if (GetCurrentTransactionNestLevel() > f->nest) {
			if (f->nest == 0 && top_abort) AbortCurrentTransaction();
			else while (GetCurrentTransactionNestLevel() > f->nest) RollbackAndReleaseCurrentSubTransaction();
			MemoryContextSwitchTo(f->cxt); CurrentResourceOwner = f->owner;
		}
		if (trap) ereport(ERROR, (errcode(ERRCODE_INTERNAL_ERROR), errmsg("Blood %s", trap)));
		if (f->aborted) ReThrowError(f->err);
		ereport(ERROR, (errcode(ERRCODE_RAISE_EXCEPTION), errmsg("%s", f->own ? f->own : "failed without a message")));
	}
	if (f->err_cxt) MemoryContextDelete(f->err_cxt);
}

/* The author's own error. A Postgres error already saved wins. */
void sh_raise(const uint8 *s, size_t n)
{
	top->own = MemoryContextAllocZero(err_cxt(top), n + 1);
	memcpy(top->own, s, n);
}

#define ENTRY(call) do { Frame f; int32 rc; enter(&f); rc = (call); leave(&f, rc); } while (0)
