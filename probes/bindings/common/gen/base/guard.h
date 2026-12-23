/* Stand-in for the guard macros of docs/plan/02-runtime-safety.md. pgood_catch saves the error. */
extern int pgood_catch(MemoryContext cxt);
#define GUARD(...) \
	MemoryContext cxt_ = CurrentMemoryContext; volatile int32 rc_ = 0; \
	PG_TRY(); { __VA_ARGS__; } PG_CATCH(); { rc_ = pgood_catch(cxt_); } PG_END_TRY(); return rc_
