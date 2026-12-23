/* What C code that failed leaves in the backend, and what a Blood defer meets before anything aborts. */
#include "frame.h"
#include "access/heapam.h"
#include "access/table.h"
#include "access/tableam.h"
#include "commands/sequence.h"
#include "storage/buf_internals.h"
#include "storage/bufmgr.h"
#include "utils/rel.h"
#include "utils/snapmgr.h"

enum { PAGE = 1, SPI, SNAPSHOT };					/* what Blood holds */
enum { NEXTVAL = 1, LOCKED_PAGE, OPEN_SPI, OPEN_SNAPSHOT, OTHER_USER, SLOT };	/* what fails */

extern int32 rt_hold_and_fail(int32 what, int32 how, int32 where);
static Oid	table, sequence, seen_early;
static int32 state;
static Buffer page;
static char given[256];

static bool
content_locked(Buffer b)
{
#if PG_VERSION_NUM >= 190000
	return !BufferIsLocal(b) && BufferIsLockedByMe(b);
#else
	return !BufferIsLocal(b) && LWLockHeldByMe(BufferDescriptorGetContentLock(GetBufferDescriptor(b - 1)));
#endif
}

/*
 * Is this the backend's only pin of the page? Then no live code has it locked,
 * whoever wrote it: a page is only ever locked through a pin that stays.
 */
static bool
only_pin(Buffer b)
{
	bool		only = true;
#if PG_VERSION_NUM >= 160000
	MemoryContext cxt = CurrentMemoryContext;
	const uint32 h = InterruptHoldoffCount, q = QueryCancelHoldoffCount;

	PG_TRY();
	{
		CheckBufferIsPinnedOnce(b);
	}
	PG_CATCH();
	{
		MemoryContextSwitchTo(cxt);
		FlushErrorState();
		InterruptHoldoffCount = h;
		QueryCancelHoldoffCount = q;
		only = false;
	}
	PG_END_TRY();
#endif
	return only;
}

static void
drop_leftover(Buffer b)
{
	HOLD_INTERRUPTS();			/* the count was restored, and unlocking lowers it */
	LockBuffer(b, BUFFER_LOCK_UNLOCK);
}

/* What the shim behind every unpin does. */
static void
unpin(PgoodFrame *f, Buffer b)
{
	if (content_locked(b) && !BROKEN("unpin-locked"))
	{
		if (BROKEN("unlock-any"))
			drop_leftover(b);
		else if (f->aborted)
			return;				/* the abort releases lock and pin, in that order */
#if PG_VERSION_NUM >= 190000
		else if (only_pin(b))	/* left by code that failed in a subtransaction */
			drop_leftover(b);
#endif
	}
	ReleaseBuffer(b);
}

int32
rt_take(int32 what)
{
	PGOOD_TRY();
	if (what == PAGE)
	{
		Relation	r = table_open(table, AccessShareLock);

		page = ReadBuffer(r, 0);
		table_close(r, AccessShareLock);
	}
	else if (what == SPI)
	{
		SPI_connect();
		MemoryContextSwitchTo(_cxt);
	}
	else
		PushActiveSnapshot(GetLatestSnapshot());
	PGOOD_END();
}

static int32
give(int32 what)
{
	PGOOD_TRY_CLEANUP();
	if (what == PAGE)
		unpin(_f, page);
	else if (what == SPI)
	{
		SPI_finish();
		MemoryContextSwitchTo(_cxt);
	}
	else
		PopActiveSnapshot();
	PGOOD_END();
}

/* Records how it went, because the first error stays in charge of the frame. */
void
rt_give(int32 what)
{
	PgoodFrame *f = pgood_top;
	PgoodSaved *s;

	strlcpy(given, "released", sizeof given);
	if (give(what) == 0)
		return;
	s = &f->saved[(f->nsaved - 1) % PGOOD_SAVED];
	strlcpy(given, s->edata ? s->edata->message : "?", sizeof given);
}

int32
rt_fail(int32 how)
{
	PGOOD_TRY();
	switch (how)
	{
		case NEXTVAL:				/* fails on lock_timeout, with the owner changed */
			(void) DirectFunctionCall1(nextval_oid, ObjectIdGetDatum(sequence));
			break;
		case LOCKED_PAGE:
			LockBuffer(page, BUFFER_LOCK_EXCLUSIVE);
			elog(ERROR, "failed with the page locked");
		case OPEN_SPI:
			SPI_connect();
			elog(ERROR, "failed with SPI connected");
		case OPEN_SNAPSHOT:
			PushActiveSnapshot(GetLatestSnapshot());
			elog(ERROR, "failed with a snapshot active");
		case OTHER_USER:
			SetUserIdAndSecContext(GetUserId() + 1, SECURITY_RESTRICTED_OPERATION);
			elog(ERROR, "failed as another user");
		case SLOT:
			SPI_connect();
			SPI_execute("select pg_replication_slot_advance('unused', pg_current_wal_lsn())", false, 0);
			SPI_finish();
	}
	PGOOD_END();
}

/* Two pins of one page, 0 and 1, a page guard through either, and a scan. Each shim adds a word to the trace. */
static Buffer pins[2];
static TableScanDesc scan;
static char trace[256];
#define TRACE(...) snprintf(trace + strlen(trace), sizeof trace - strlen(trace), __VA_ARGS__)

int32
rt_pin(int32 i)
{
	PGOOD_TRY();
	{
		Relation	r = table_open(table, AccessShareLock);

		pins[i] = ReadBuffer(r, 0);
		table_close(r, AccessShareLock);
	}
	PGOOD_END();
}
int32
rt_unpin(int32 i)
{
	PGOOD_TRY_CLEANUP();
	unpin(_f, pins[i]);
	TRACE("unpin%d%s ", i, i == 1 && content_locked(pins[0]) ? "(locked)" : "");	/* pin 0 always goes last */
	PGOOD_END();
}
int32
rt_lock(int32 i)
{
	PGOOD_TRY();
	if (content_locked(pins[i]) && !BROKEN("lock-twice"))
	{
#if PG_VERSION_NUM >= 190000
		if (only_pin(pins[i]))
			drop_leftover(pins[i]);
		else
#endif
			ereport(ERROR, (errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE), errmsg("this session has the page locked already")));
	}
	LockBuffer(pins[i], BUFFER_LOCK_EXCLUSIVE);
	TRACE("lock%d ", i);
	PGOOD_END();
}
/* Only a live guard calls this. If failed code has unlocked its page, the count still has to go down. */
int32
rt_unlock(int32 i)
{
	PGOOD_TRY_CLEANUP();
	if (content_locked(pins[i]))
		LockBuffer(pins[i], BUFFER_LOCK_UNLOCK);
	else
	{
		TRACE("lost ");
		RESUME_INTERRUPTS();
	}
	TRACE("unlock%d:%u ", i, InterruptHoldoffCount);
	PGOOD_END();
}
/* 0: just fails. 1: locks the page of pin 0 and fails. 2: unlocks it and fails. 3: unlocks, relocks and fails. 4: 3 without failing. */
int32
rt_fail_page(int32 how)
{
	PGOOD_TRY();
	if (how == 1)
		LockBuffer(pins[0], BUFFER_LOCK_EXCLUSIVE);
	if (how >= 2)
		LockBuffer(pins[0], BUFFER_LOCK_UNLOCK);
	if (how >= 3)
		LockBuffer(pins[0], BUFFER_LOCK_SHARE);
	if (how != 4)
		elog(ERROR, "C code failed");
	PGOOD_END();
}
int32
rt_scan_open(void)
{
	PGOOD_TRY();
	{
		Relation	r = table_open(table, AccessShareLock);

#if PG_VERSION_NUM >= 190000
		scan = table_beginscan(r, GetActiveSnapshot(), 0, NULL, 0);
#else
		scan = table_beginscan(r, GetActiveSnapshot(), 0, NULL);
#endif
		heap_getnext(scan, ForwardScanDirection);
		table_close(r, NoLock);
	}
	PGOOD_END();
}
/* As a serialization failure does: heap_prepare_pagescan checks for one while it has the page locked. */
int32
rt_scan_fail(void)
{
	PGOOD_TRY();
	LockBuffer(((HeapScanDesc) scan)->rs_cbuf, BUFFER_LOCK_SHARE);
	elog(ERROR, "could not serialize access");
	PGOOD_END();
}
/* Moves to a later page, which the current resource owner then has pinned, and fails. */
int32
rt_scan_walk(void)
{
	PGOOD_TRY();
	for (int i = 0; i < 300; i++)
		heap_getnext(scan, ForwardScanDirection);
	elog(ERROR, "failed on another page");
	PGOOD_END();
}
int32
rt_scan_end(void)
{
	PGOOD_TRY_CLEANUP();
	if (!_f->aborted || BROKEN("end-scan"))
		table_endscan(scan);
	PGOOD_END();
}

/* A getter as the nothrow class would bind it. */
void rt_look(void) { seen_early = GetUserId(); }
void rt_caught(int32 s) { state = s; }

/* where: 0 no subtransaction, 1 all of it inside one, 2 only the failure inside one */
F(hold_and_fail)
{
	Oid			user = GetUserId();
	ResourceOwner owner = CurrentResourceOwner;
	Snapshot	snap = GetActiveSnapshot();
	int			i;

	table = PG_GETARG_OID(3);
	sequence = PG_GETARG_OID(4);
	strlcpy(given, "nothing", sizeof given);
	state = 0;
	ENTER(rt_hold_and_fail(PG_GETARG_INT32(0), PG_GETARG_INT32(1), PG_GETARG_INT32(2)));
	i = SPI_connect() == SPI_OK_CONNECT ? SPI_finish() == SPI_OK_FINISH : 0;
	PG_RETURN_TEXT_P(cstring_to_text(psprintf("%s %s owner=%d snapshot=%d user=%d spi=%d", unpack_sql_state(state), given, owner == CurrentResourceOwner,
											  snap == GetActiveSnapshot(), user == GetUserId(), i)));
}
extern int32 rt_pages(int32 scenario), rt_borrower(void);
F(pages)
{
	table = PG_GETARG_OID(1);
	trace[0] = 0;
	ENTER(rt_pages(PG_GETARG_INT32(0)));
	PG_RETURN_TEXT_P(cstring_to_text(trace));
}
F(traced) { PG_RETURN_TEXT_P(cstring_to_text(trace)); }

/* A live lock that this library's shims know nothing about: C code, or another PGOOD library, that calls in. */
F(foreign_lock)
{
	Relation	r;
	bool		kept;

	table = PG_GETARG_OID(0);
	r = table_open(table, AccessShareLock);
	page = pins[0] = ReadBuffer(r, 0);
	LockBuffer(page, BUFFER_LOCK_EXCLUSIVE);
	trace[0] = 0;
	ENTER(rt_borrower());
	kept = content_locked(page);
	if (kept)
		LockBuffer(page, BUFFER_LOCK_UNLOCK);
	ReleaseBuffer(page);
	table_close(r, AccessShareLock);
	PG_RETURN_TEXT_P(cstring_to_text(psprintf("%s%s", trace, kept ? "kept" : "lost")));
}
F(gave) { PG_RETURN_TEXT_P(cstring_to_text(given)); }
F(user_seen_early) { PG_RETURN_BOOL(seen_early == GetUserId()); }

/* Can this backend lock the page? Not if someone, dead or alive, still holds it. */
F(page_is_free)
{
	Relation	r = table_open(PG_GETARG_OID(0), AccessShareLock);
	Buffer		b = ReadBuffer(r, 0);
	bool		got = ConditionalLockBuffer(b);

	if (got)
		LockBuffer(b, BUFFER_LOCK_UNLOCK);
	ReleaseBuffer(b);
	table_close(r, AccessShareLock);
	PG_RETURN_BOOL(got);
}
