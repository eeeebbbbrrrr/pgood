/* Test material: C code that fails half-way. */
#include "postgres.h"
#include "access/table.h"
#include "executor/spi.h"
#include "miscadmin.h"
#include "storage/bufmgr.h"
#include "utils/snapmgr.h"

void fail_page(Buffer page) { LockBuffer(page, BUFFER_LOCK_EXCLUSIVE); elog(ERROR, "failed with our page locked"); }
void fail_locked(Oid table) { fail_page(ReadBuffer(table_open(table, AccessShareLock), 0)); }
void
fail_as_another(void)
{
	SPI_connect();
	PushActiveSnapshot(GetLatestSnapshot());
	SetUserIdAndSecContext(GetUserId() + 1, SECURITY_RESTRICTED_OPERATION);
	elog(ERROR, "failed as another user, with SPI connected and a snapshot active");
}
