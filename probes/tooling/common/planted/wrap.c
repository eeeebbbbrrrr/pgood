#include "postgres.h"
#include "fmgr.h"
#include <stdlib.h>
#include <string.h>
PG_MODULE_MAGIC;
uint64 pl_block(uint64 n) { return (uint64) malloc(n); }
void pl_drop(uint64 p) { free((void *) p); }
__attribute__((noinline)) void pl_fill(uint64 p, uint64 n) { char *c = (char *) p; for (uint64 i = 0; i < n; i++) c[i] = 7; }
uint64 pl_address(const uint8 *p, uint64 n) { return (uint64) p; }
extern int32 pl_run(int32, uint64);
PG_FUNCTION_INFO_V1(planted); Datum planted(PG_FUNCTION_ARGS) { PG_RETURN_INT32(pl_run(PG_GETARG_INT32(0), PG_GETARG_INT64(1))); }
