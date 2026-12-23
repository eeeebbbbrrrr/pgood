/* The fixed C of docs/plan/02-runtime-safety.md, section 2. Everything else in C is generated and uses these macros. */
#include "postgres.h"
#include "fmgr.h"
#include "miscadmin.h"
#include "utils/memutils.h"

/* One call from Postgres into Blood. Blood reads and writes the two fields; C only raises `error`. */
typedef struct PgoodCall
{
	struct PgoodCall *outer;
	ErrorData  *error;			/* raised when Blood returns */
	int32		level;			/* the outermost open subxact, or 0 */
} PgoodCall;

extern PgoodCall *pgood_call;
extern uint64 pgood_slot[2];	/* an address and a length, which Blood reads back as a view (03, section 13.1) */
extern ErrorData *pgood_catch(MemoryContext cxt);
extern void pgood_trap(void);
extern void pgood_report(void);	/* Blood: what a callback that must not raise does with an error */
extern void pgood_forget(void);	/* Blood: does nothing; entering Blood clears the last trap */
extern void pgood_raise(void) __attribute__((noreturn));
extern int32 blood_last_trap_code(void);

/* The body of every wrapper: NULL, or the error that Postgres raised. */
#define PGOOD_WRAP(...) \
	MemoryContext const cxt_ = CurrentMemoryContext; \
	PG_TRY(); { __VA_ARGS__; } PG_CATCH(); { return pgood_catch(cxt_); } PG_END_TRY(); \
	return NULL

/* The body of every entry point. FAILED runs if an error waits, also after a trap: pgood_raise or pgood_report. */
#define PGOOD_ENTER(CALL, FAILED) \
	PgoodCall	c_ = {pgood_call}; \
	pgood_call = &c_; \
	CALL; \
	if (unlikely(c_.error || blood_last_trap_code())) { pgood_trap(); FAILED(); } \
	pgood_call = c_.outer

/* The body of the entry point for emit_log_hook. The message is still on Postgres's error stack, so nothing here may touch
 * that: a trap is forgotten, and the message goes on. */
#define PGOOD_LOG(CALL) \
	PgoodCall	c_ = {pgood_call}; \
	pgood_call = &c_; \
	CALL; \
	if (unlikely(blood_last_trap_code())) pgood_forget(); \
	pgood_call = c_.outer

/* The body of a callback that must not raise. Its caller may be holding interrupts, and raising an error, even one that
 * is caught, sets both counts to 0. */
#define PGOOD_CALLBACK(CALL) \
	uint32 const h_ = InterruptHoldoffCount, q_ = QueryCancelHoldoffCount; \
	PGOOD_ENTER(CALL, pgood_report); \
	InterruptHoldoffCount = h_; \
	QueryCancelHoldoffCount = q_
