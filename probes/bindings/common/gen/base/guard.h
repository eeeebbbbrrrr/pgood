/* The guard of docs/plan/02-runtime-safety.md, section 2.3, without its frame. pgood_catch saves the error. */
#include "miscadmin.h"
#include "utils/resowner.h"
extern void pgood_catch(MemoryContext cxt, ResourceOwner owner, uint32 holdoff, uint32 cancel_holdoff);

/* What is restored is what was current when the shim was entered, and only after a failure. */
#define PGOOD_TRY_(owner_) \
	MemoryContext const _cxt = CurrentMemoryContext; \
	ResourceOwner const _o = (owner_); \
	const uint32 _h = InterruptHoldoffCount, _q = QueryCancelHoldoffCount; \
	volatile int32 _rc = 0; \
	PG_TRY();
#define PGOOD_TRY() PGOOD_TRY_(CurrentResourceOwner)
/* For a function that can end the transaction or subtransaction it is called in: the old owner may be freed. */
#define PGOOD_TRY_XACT() PGOOD_TRY_(NULL)
#define PGOOD_END() \
	PG_CATCH(); { pgood_catch(_cxt, _o, _h, _q); _rc = 1; } PG_END_TRY(); \
	return _rc
