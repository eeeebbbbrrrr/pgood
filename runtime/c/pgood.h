/* The fixed C of docs/plan/02-runtime-safety.md, section 2. Everything else in C is generated and uses these macros. */
#include "postgres.h"
#include "fmgr.h"
#include "miscadmin.h"
#include "utils/builtins.h"
#include "utils/memutils.h"

/* One call from Postgres into Blood. Blood decides what waits in `error`; C only raises it. */
typedef struct PgoodCall
{
	struct PgoodCall *outer;
	ErrorData  *error;			/* raised when Blood returns */
	bool		isnull;			/* the result is NULL */
	sigjmp_buf *back;			/* where a trap goes in an entry point that must not raise */
	bool		trapped;		/* a trap here is not reported, or not again */
	bool		passed;			/* the error is that of the hook before this one */
} PgoodCall;

extern PgoodCall *pgood_call;
extern uint64 pgood_slot[3];	/* an address and a length, which Blood reads back as a view (03, section 13.1); 1 if the
								 * database is known to be UTF-8 */
extern uint64 pgsys_session;	/* Blood: the values that it keeps for the session (held.blood) */
extern ErrorData *pgood_catch(MemoryContext cxt);
extern void pgood_report(void);	/* Blood: what a callback that must not raise does with an error */
extern void pgood_raise(void) __attribute__((noreturn));

/* The body of every wrapper: NULL, or the error that Postgres raised. */
#define PGOOD_WRAP(...) \
	MemoryContext const cxt_ = CurrentMemoryContext; \
	PG_TRY(); { __VA_ARGS__; } PG_CATCH(); { return pgood_catch(cxt_); } PG_END_TRY(); \
	return NULL

/* The body of every entry point. FAILED runs if an error waits: pgood_raise or pgood_report. A trap does not come back
 * here but goes to blood_host_trap. */
#define PGOOD_ENTER(CALL, FAILED) \
	PgoodCall	c_ = {pgood_call}; \
	pgood_call = &c_; \
	CALL; \
	if (unlikely(c_.error)) { FAILED(); } \
	pgood_call = c_.outer

/* After PGOOD_ENTER, for a text that Blood only has a view of, which it says with 1. No frame of Blood is left, so no guard is needed. */
#define PGOOD_TEXT() cstring_to_text_with_len((const char *) pgood_slot[0], (int) pgood_slot[1])

/* For an input function: where its caller wants an error to be noted and not raised, or 0. */
#if PG_VERSION_NUM >= 160000
#include "nodes/miscnodes.h"
#define PGOOD_SOFT() (fcinfo->context && IsA(fcinfo->context, ErrorSaveContext) ? (uint64) fcinfo->context : 0)
#else
#define PGOOD_SOFT() 0
#endif

/* The body of the entry point for emit_log_hook. The message is still on Postgres's error stack, so nothing here may touch
 * that: a trap is forgotten, and the message goes on. */
#define PGOOD_LOG(CALL) \
	sigjmp_buf	b_; \
	PgoodCall	c_ = {pgood_call, .back = &b_, .trapped = true}; \
	pgood_call = &c_; \
	if (!sigsetjmp(b_, 0)) CALL; \
	pgood_call = c_.outer

/* The body of a callback that must not raise. Its caller may be holding interrupts, and raising an error, even one that
 * is caught, sets both counts to 0. A trap in the report ends it. */
#define PGOOD_REPORT() c_.trapped = true; if (!sigsetjmp(b_, 0)) pgood_report()
#define PGOOD_CALLBACK(CALL) \
	uint32 const h_ = InterruptHoldoffCount, q_ = QueryCancelHoldoffCount; \
	sigjmp_buf	b_; \
	PGOOD_ENTER(c_.back = &b_; if (!sigsetjmp(b_, 0)) CALL, PGOOD_REPORT); \
	InterruptHoldoffCount = h_; \
	QueryCancelHoldoffCount = q_

/* The same for a hook. An error of the hook that was there before is none of its business and goes on, as it does in C. */
#define PGOOD_PASS() if (c_.passed) pgood_raise(); PGOOD_REPORT()
#define PGOOD_HOOK(CALL) \
	uint32 const h_ = InterruptHoldoffCount, q_ = QueryCancelHoldoffCount; \
	sigjmp_buf	b_; \
	PGOOD_ENTER(c_.back = &b_; if (!sigsetjmp(b_, 0)) CALL, PGOOD_PASS); \
	InterruptHoldoffCount = h_; \
	QueryCancelHoldoffCount = q_
