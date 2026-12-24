/* Only for the test build: failures on purpose (docs/plan/06-tooling-and-testing.md, section 10). */
#include "aorta.h"
#include "access/xact.h"
#include "storage/lock.h"
#include <sys/mman.h>
#include <unistd.h>
#ifdef __APPLE__
#include <mach/mach.h>
#include <malloc/malloc.h>
/* mprotect says yes, and the page stays as it was. */
#define WRITABLE(P, N) (vm_protect(mach_task_self(), (vm_address_t) (P), (N), false, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) == KERN_SUCCESS)
#else
#include <malloc.h>
#define WRITABLE(P, N) (mprotect((void *) (P), (N), PROT_READ | PROT_WRITE) == 0)
#endif

uint32		aorta_fault;		/* runtime/testing/fault.blood sets it */
char	   *aorta_said;
extern ErrorData *aorta_copy(void);
extern void aorta_trapped(int32 code, const uint8 *msg, size_t len);
extern void aorta_trapped_once(int32 code, const uint8 *msg, size_t len);
extern uint64 __blood_heap_allocs, __blood_heap_deadline;	/* Blood's own count, and where it traps; not thread-local in a library */

/* The test build's aorta.c calls this for CopyErrorData. */
ErrorData *
aorta_copy(void)
{
	if (aorta_fault == 1)
		elog(ERROR, "simulated failure while copying");
	return CopyErrorData();
}

/* And this for aorta_trapped: one allocation fails, not also those of the report. */
void
aorta_trapped_once(int32 code, const uint8 *msg, size_t len)
{
	__blood_heap_deadline = UINT64_MAX;
	aorta_trapped(code, msg, len);
}

static MemoryContextMethods real;	/* Postgres's own, of the kind that nearly every context has */
static uint64 seen, nth, from;

/* Every allocation may fail, except where Postgres itself does not survive it. */
static bool
fails(MemoryContext c, Size n)
{
	/* It keeps memory back for errors and for rollbacks. */
	if (c == ErrorContext || strcmp(c->name, "TransactionAbortContext") == 0)
		return false;
	/* An error here is meant to end the session: in a critical section, and while a subtransaction starts. */
	if (CritSectionCount > 0 || ExitOnAnyError)
		return false;
#if PG_VERSION_NUM < 170000
	if (!IsTransactionState())	/* the same, but these notice only at the next step */
		return false;
#endif
	/* An entry of the statistics stays without its reference, and an assert of pgstat_shmem.c finds that later. */
	if (strncmp(c->name, "PgStat", 6) == 0)
		return false;
	/* A lock stays in its table without a list of owners, and the next request for it writes through NULL (lock.c). */
	if (c == TopMemoryContext && n == 8 * sizeof(LOCALLOCKOWNER))
		return false;
	return ++seen == nth;
}
#if PG_VERSION_NUM >= 170000
static void *
none(int flags)
{
	if (!(flags & MCXT_ALLOC_NO_OOM))
		ereport(ERROR, errcode(ERRCODE_OUT_OF_MEMORY), errmsg("out of memory"), errdetail("Allocation %llu failed on purpose.", (unsigned long long) nth));
	return NULL;
}
static void *alloc(MemoryContext c, Size n, int flags) { return fails(c, n) ? none(flags) : real.alloc(c, n, flags); }
static void *again(void *p, Size n, int flags) { return fails(GetMemoryChunkContext(p), n) ? none(flags) : real.realloc(p, n, flags); }
#elif PG_VERSION_NUM >= 160000	/* here the caller raises the error */
static void *alloc(MemoryContext c, Size n) { return fails(c, n) ? NULL : real.alloc(c, n); }
static void *again(void *p, Size n) { return fails(GetMemoryChunkContext(p), n) ? NULL : real.realloc(p, n); }
#else
static void *alloc(MemoryContext c, Size n) { return fails(c, n) ? NULL : real.alloc(c, n); }
static void *again(MemoryContext c, void *p, Size n) { return fails(c, n) ? NULL : real.realloc(c, p, n); }
#endif

/* aorta_fail(postgres, blood): from now on the allocation of that number fails, in Postgres or on Blood's heap; 0 for none.
 * Returns how many both have made since the last call. */
PG_FUNCTION_INFO_V1(entry_fail);
Datum
entry_fail(PG_FUNCTION_ARGS)
{
	int64		blood = PG_GETARG_INT64(1);
	char	   *made = psprintf("%llu %llu", (unsigned long long) seen, (unsigned long long) (__blood_heap_allocs - from));

	if (!real.alloc)
	{
		MemoryContextMethods *m = (MemoryContextMethods *) TopMemoryContext->methods;
		uintptr_t	page = (uintptr_t) m & ~((uintptr_t) sysconf(_SC_PAGESIZE) - 1);

		if (!WRITABLE(page, (uintptr_t) (m + 1) - page))
			elog(ERROR, "cannot change how contexts allocate");
		real = *m;
		m->alloc = alloc;
		m->realloc = again;
	}
	from = __blood_heap_allocs;
	__blood_heap_deadline = blood ? from + blood - 1 : UINT64_MAX;
	aorta_fault = 0;
	seen = 0;
	nth = PG_GETARG_INT64(0);
	PG_RETURN_TEXT_P(cstring_to_text(made));
}

/* What malloc has given out, less what is in contexts: with BLOOD_RT_NOCACHE=1 in the server's environment, Blood's heap. */
PG_FUNCTION_INFO_V1(entry_heap);
Datum
entry_heap(PG_FUNCTION_ARGS)
{
#ifdef __APPLE__
	malloc_statistics_t s;

	malloc_zone_statistics(NULL, &s);
	PG_RETURN_INT64((int64) s.size_in_use - (int64) MemoryContextMemAllocated(TopMemoryContext, true));
#else
	struct mallinfo2 s = mallinfo2();

	PG_RETURN_INT64((int64) (s.uordblks + s.hblkhd) - (int64) MemoryContextMemAllocated(TopMemoryContext, true));
#endif
}
