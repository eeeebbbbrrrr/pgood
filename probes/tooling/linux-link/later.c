/* read_stream_begin_relation first appears in Postgres 17. The declaration is ours, so this compiles for every major. */
#include "postgres.h"
#include "fmgr.h"
PG_MODULE_MAGIC;
extern void *read_stream_begin_relation(void);
PG_FUNCTION_INFO_V1(later); Datum later(PG_FUNCTION_ARGS) { void *volatile p = (void *) read_stream_begin_relation; PG_RETURN_BOOL(p != NULL); }   /* volatile, or the compiler decides the answer itself */
