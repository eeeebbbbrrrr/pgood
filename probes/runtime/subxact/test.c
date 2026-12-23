/* Test material: C code that fails with a subtransaction of its own open. */
#include "postgres.h"
#include "access/xact.h"
void leaves_one_open(void) { BeginInternalSubTransaction(NULL); elog(ERROR, "C code failed"); }
