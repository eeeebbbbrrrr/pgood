/* What C code that failed leaves in the backend, and what a Blood defer meets before anything aborts. */
#include "frame.h"
#include "access/table.h"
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
	{
		/* Only code that failed can have left the page locked: a page guard borrows the pin. */
		if (content_locked(page) && !BROKEN("unlock-first"))
		{
			HOLD_INTERRUPTS();		/* the count was restored, and unlocking lowers it */
			LockBuffer(page, BUFFER_LOCK_UNLOCK);
		}
		ReleaseBuffer(page);
	}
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
