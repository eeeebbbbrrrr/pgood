#include "frame.h"
#include "replication/slot.h"
PG_MODULE_MAGIC;

PgoodFrame *pgood_top;
char		pgood_broken[32];
static uint64 serial;

/* The next slot, evicting the oldest error but never the one that aborted the frame. */
static PgoodSaved *
slot(PgoodFrame *f)
{
	PgoodSaved *s;
	bool		used;

	do
	{
		s = &f->saved[f->nsaved % PGOOD_SAVED];
		used = f->nsaved++ >= PGOOD_SAVED;
	} while (used && f->aborted && s->id == f->abort_id && !BROKEN("keep-abort-slot"));
	/* Not FreeErrorData: it leaves four of the strings that CopyErrorData allocates. */
	if (!used)
		s->cxt = NULL;
	else if (s->edata && BROKEN("evict-by-reset"))
		FreeErrorData(s->edata);
	else if (s->cxt)
		MemoryContextReset(s->cxt);
	s->id = ++serial;
	s->edata = NULL;
	s->own = false;
	s->sqlstate = ERRCODE_INTERNAL_ERROR;
	return s;
}

static MemoryContext
slot_cxt(PgoodFrame *f, PgoodSaved *s)
{
	if (!f->error_cxt)
		f->error_cxt = AllocSetContextCreate(f->entry_cxt, "pgood errors", ALLOCSET_SMALL_SIZES);
	if (!s->cxt)
		s->cxt = AllocSetContextCreate(f->error_cxt, "pgood error", ALLOCSET_SMALL_SIZES);
	return s->cxt;
}

static void
save(PgoodFrame *f, PgoodSaved *s)
{
	MemoryContextSwitchTo(slot_cxt(f, s));
	if (BROKEN("fail-while-saving") || BROKEN("fail-while-saving, no guard"))
		elog(ERROR, "simulated failure while copying");
	s->edata = CopyErrorData();
}

pg_noinline void
pgood_catch(PgoodFrame *f, MemoryContext cxt, ResourceOwner owner, uint32 holdoff, uint32 cancel_holdoff)
{
	PgoodSaved *s = slot(f);
	bool		sticky;

	pgood_top = f;				/* inner frames died in the jump */
	s->sqlstate = geterrcode();

	/* PG_CATCH already popped our handler: an error here would jump over Blood. */
	if (BROKEN("fail-while-saving, no guard"))
		save(f, s);
	PG_TRY();
	{
		save(f, s);
	}
	PG_CATCH();
	{
		s->edata = NULL;
	}
	PG_END_TRY();
	FlushErrorState();
	MemoryContextSwitchTo(cxt);
	/* nextval and others change the owner without PG_TRY and count on an abort to repair it. */
	if (owner && !BROKEN("restore-owner"))
		CurrentResourceOwner = BROKEN("owner-of-shim") ? f->owner : owner;
	if (!BROKEN("restore-holdoff"))
	{
		InterruptHoldoffCount = holdoff;
		QueryCancelHoldoffCount = cancel_holdoff;
	}
	sticky = (s->sqlstate == ERRCODE_QUERY_CANCELED || s->sqlstate == ERRCODE_ASSERT_FAILURE) && !BROKEN("sticky");
	/* A failure during cleanup does not replace the reason for it, but a cancel replaces anything. */
	if (f->aborted && (f->abort_sticky || !sticky) && !BROKEN("first-error-stays"))
	{
		f->abort_level = Min(f->abort_level, GetCurrentTransactionNestLevel());
		return;
	}
	f->aborted = true;
	f->abort_level = GetCurrentTransactionNestLevel();
	f->abort_id = s->id;
	f->abort_sticky = sticky;
	f->abort_time = sticky ? GetCurrentTimestamp() : 0;
}

static int32
check_interrupts_guarded(void)
{
	PGOOD_TRY_CLEANUP();
	CHECK_FOR_INTERRUPTS();
	PGOOD_END();
}

/*
 * A guarded call in an aborted frame. It does nothing, but a loop that ignores
 * the refusal must still notice a cancel or a termination, and must still end.
 * 1: refused. 3: refused so often after a cancel that Blood has to trap.
 */
pg_noinline int32
pgood_refuse(PgoodFrame *f)
{
	if (BROKEN("refuse-checks"))
		return 1;
	if (INTERRUPTS_PENDING_CONDITION())
		(void) check_interrupts_guarded();
	if (!f->abort_sticky || BROKEN("patience"))
		return 1;
	f->refused++;
	if (f->refused > PGOOD_PATIENCE)
		return 3;
	if (f->refused > PGOOD_PATIENCE_SLOW && GetCurrentTimestamp() - f->abort_time > USECS_PER_SEC)
		return 3;
	return 1;
}

static void
throw_saved(PgoodFrame *f, uint64 id, int sqlstate)
{
	PgoodSaved *s = NULL;

	for (uint32 i = 0; i < Min(f->nsaved, PGOOD_SAVED); i++)
		if (f->saved[i].id == id)
			s = &f->saved[i];
	if (s && s->edata && !s->own)
		ReThrowError(s->edata);
	if (s && s->edata && BROKEN("literal-text"))
		ereport(ERROR, (errcode(s->sqlstate), errmsg_internal(s->edata->message)));
	if (s && s->edata)
		ereport(ERROR, (errcode(s->sqlstate), errmsg_internal("%s", s->edata->message),
						s->edata->detail ? errdetail_internal("%s", s->edata->detail) : 0,
						s->edata->hint ? errhint("%s", s->edata->hint) : 0));
	ereport(ERROR, (errcode(s ? s->sqlstate : sqlstate),
					errmsg_internal("error detail was lost while the error was being saved")));
}

/* Blood names closures and generic functions by a 64-digit hash. A user has no use for it. */
static void
strip_hashes(char *s)
{
	for (char *p = s; (p = strchr(p, '#')) != NULL;)
	{
		size_t		n = strspn(p + 1, "0123456789abcdef");

		if (n == 64)
			memmove(p, p + 1 + n, strlen(p + 1 + n) + 1);
		else
			p++;
	}
}

pg_noinline void
pgood_leave_slow(PgoodFrame *f, int32 rc, bool trapped)
{
	char		msg[1024];
	int			code = blood_last_trap_code();
	int			floor = Max(f->nest_level, 1);
	bool		canceled = f->aborted && f->abort_sticky && !BROKEN("cancel-wins");

	if (trapped)
		strlcpy(msg, blood_last_trap_msg(), sizeof msg);
	if (trapped && !BROKEN("strip-hashes"))
		strip_hashes(msg);
	pgood_top = f->prev;		/* before anything that can throw */
	MemoryContextSwitchTo(f->entry_cxt);

	if (trapped || rc != 0 || f->aborted)
	{
		if (!(BROKEN("rollback-after-commit") && PGOOD_LXID != f->lxid) && !BROKEN("rollback-on-leave"))
			while (GetCurrentTransactionNestLevel() > floor)
				RollbackAndReleaseCurrentSubTransaction();
		MemoryContextSwitchTo(f->entry_cxt);
		if (PGOOD_LXID == f->lxid)
			CurrentResourceOwner = f->owner;
		if (trapped && !canceled)
			ereport(ERROR, (errcode(code == 7 || code == 11 || code == 13 ? ERRCODE_OUT_OF_MEMORY : ERRCODE_INTERNAL_ERROR),
							errmsg_internal("Blood trap: %s", msg)));
		if (rc != 0 && !canceled)
			throw_saved(f, f->ret_id, f->ret_state);
		throw_saved(f, f->abort_id, ERRCODE_INTERNAL_ERROR);
	}
	if (f->error_cxt)
		MemoryContextDelete(f->error_cxt);
}

/* What Blood learns after a call failed: the error that aborted the frame. */
int32
rt_last_error(uint64 *id)
{
	PgoodFrame *f = pgood_top;

	*id = f->abort_id;
	for (uint32 i = 0; i < Min(f->nsaved, PGOOD_SAVED); i++)
		if (f->saved[i].id == f->abort_id)
			return f->saved[i].sqlstate;
	return ERRCODE_INTERNAL_ERROR;
}

/* hand_over: Blood returns an error that Postgres raised, or one of its own. */
void
rt_return(uint64 id, int32 state)
{
	pgood_top->ret_id = id;
	pgood_top->ret_state = BROKEN("return-state") ? ERRCODE_INTERNAL_ERROR : state;
}

static char *
field(const uint8 *p, size_t n)
{
	return n ? pnstrdup((const char *) p, n) : NULL;
}

void
rt_raise(int32 state, const uint8 *m, size_t ml, const uint8 *d, size_t dl, const uint8 *h, size_t hl)
{
	PgoodFrame *f = pgood_top;
	PgoodSaved *s = slot(f);
	MemoryContext cxt = CurrentMemoryContext;

	s->sqlstate = state;
	s->own = true;
	rt_return(s->id, state);
	PG_TRY();
	{
		ErrorData  *e;

		MemoryContextSwitchTo(slot_cxt(f, s));
		e = palloc0(sizeof *e);
		e->message = pnstrdup((const char *) m, ml);
		e->detail = field(d, dl);
		e->hint = field(h, hl);
		s->edata = e;
	}
	PG_CATCH();
	{
		FlushErrorState();
		s->edata = NULL;
	}
	PG_END_TRY();
	MemoryContextSwitchTo(cxt);
}

/* Subtransactions: section 5.2 */
int32
rt_sub_begin(int32 *at)
{
	PGOOD_TRY();
	{
		PgoodSub   *s;

		if (InterruptHoldoffCount != 0 && !BROKEN("no-sub-under-lock"))
			ereport(ERROR, (errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
							errmsg("cannot start a subtransaction while a lock is held")));
		s = MemoryContextAlloc(_f->entry_cxt, sizeof *s);
		s->cxt = _cxt;
		s->owner = CurrentResourceOwner;
		s->had_slot = MyReplicationSlot != NULL;
		BeginInternalSubTransaction(NULL);
		s->level = GetCurrentTransactionNestLevel();
		s->prev = _f->subs;
		_f->subs = s;
		MemoryContextSwitchTo(_cxt);
		*at = s->level;
	}
	PGOOD_END();
}

static void
sub_pop(PgoodFrame *f)
{
	PgoodSub   *s = f->subs;

	f->subs = s->prev;
	MemoryContextSwitchTo(s->cxt);
	CurrentResourceOwner = BROKEN("owner-per-level") ? f->owner : s->owner;
	pfree(s);
}

int32
rt_sub_commit(int32 at)
{
	PGOOD_TRY_XACT();
	{
		Assert(GetCurrentTransactionNestLevel() == at);
		ReleaseCurrentSubTransaction();
		sub_pop(_f);
	}
	PGOOD_END();
}

static int32
sub_rollback_guarded(int32 at, bool any)
{
	PGOOD_TRY_XACT_CLEANUP();
	bool		had_slot = true;

	{
		if (BROKEN("rollback-to-level"))
			RollbackAndReleaseCurrentSubTransaction();
		else
			while (GetCurrentTransactionNestLevel() >= at)
				RollbackAndReleaseCurrentSubTransaction();
		while (_f->subs && _f->subs->level >= at)
		{
			had_slot = _f->subs->had_slot;
			sub_pop(_f);
		}
		/* Only PostgresMain releases a slot after an error; a subtransaction abort does not. */
		if (MyReplicationSlot && !had_slot && !BROKEN("release-slot"))
			ReplicationSlotRelease();
		if (_f->aborted && _f->abort_level >= at)
		{
			if (_f->abort_sticky && !any)
				_f->abort_level = BROKEN("sticky-moves-out") ? 0 : at - 1;
			else
				_f->aborted = _f->abort_sticky = false;
		}
	}
	PGOOD_END();
}

void
rt_sub_rollback(int32 at, int32 any)
{
	if (sub_rollback_guarded(at, any) != 0)
		pgood_top->abort_level = 0; /* nothing can clear this mark now */
}

int32
rt_check_interrupts(void)
{
	if (likely(!INTERRUPTS_PENDING_CONDITION() && (!pgood_top->aborted || BROKEN("check-sees-abort"))))
		return 0;
	{
		PGOOD_TRY();
		CHECK_FOR_INTERRUPTS();
		PGOOD_END();
	}
}

int32
rt_check_stack(void)
{
	PGOOD_TRY();
	check_stack_depth();
	PGOOD_END();
}

void rt_hold(void) { HOLD_INTERRUPTS(); }
void rt_resume(void) { RESUME_INTERRUPTS(); }

/* One statement through SPI. The first column of the first row comes back as an int, if there is one. */
int32
rt_spi(const uint8 *sql, size_t n, int32 *out)
{
	PGOOD_TRY();
	{
		if (!IsTransactionState())	/* SPI would leave its stack in a state that nothing cleans up */
			ereport(ERROR, (errcode(ERRCODE_NO_ACTIVE_SQL_TRANSACTION), errmsg("no transaction is in progress")));
		SPI_connect();
		if (SPI_execute(pnstrdup((const char *) sql, n), false, 0) == SPI_OK_SELECT && SPI_processed > 0)
		{
			char	   *v = SPI_getvalue(SPI_tuptable->vals[0], SPI_tuptable->tupdesc, 1);

			if (v)
				*out = atoi(v);
		}
		SPI_finish();
	}
	PGOOD_END();
}

/* A cleanup call that fails, as a reset callback under MemoryContextDelete could. */
int32
rt_bad_cleanup(void)
{
	PGOOD_TRY_CLEANUP();
	elog(ERROR, "cleanup failed too");
	PGOOD_END();
}

int64 rt_now_ms(void) { return GetCurrentTimestamp() / 1000; }

/* Probe only: a count that Blood code bumps, to see which defers ran. */
int32		rt_notes;
void rt_note(void) { rt_notes++; }

F(break_rule)
{
	text_to_cstring_buffer(PG_GETARG_TEXT_PP(0), pgood_broken, sizeof pgood_broken);
	PG_RETURN_VOID();
}

static int
count_contexts(MemoryContext c)
{
	int			n = strncmp(c->name, "pgood", 5) == 0;

	for (c = c->firstchild; c; c = c->nextchild)
		n += count_contexts(c);
	return n;
}

/* Everything a failure could have left wrong in the backend. */
F(frame_state)
{
	PG_RETURN_TEXT_P(cstring_to_text(psprintf("top=%d level=%d holdoff=%u/%u contexts=%d",
											  pgood_top != NULL, GetCurrentTransactionNestLevel(),
											  InterruptHoldoffCount, QueryCancelHoldoffCount,
											  count_contexts(TopMemoryContext))));
}
