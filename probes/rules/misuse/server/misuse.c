/* Four misuses that Postgres accepts without a word, each beside the correct use. */
#include "postgres.h"
#include "fmgr.h"
#include "access/genam.h"
#include "access/relscan.h"
#include "access/table.h"
#include "access/tableam.h"
#include "catalog/index.h"
#include "executor/tuptable.h"
#include "nodes/execnodes.h"
#include "nodes/tidbitmap.h"
#include "storage/bufmgr.h"
#include "utils/builtins.h"
#include "utils/fmgroids.h"
#include "utils/rel.h"
#include "utils/snapmgr.h"
PG_MODULE_MAGIC;
#if PG_VERSION_NUM >= 190000
#define BEGIN_IX(h, i, s, n) index_beginscan(h, i, s, NULL, n, 0, 0)
#define BEGIN_BM(i, s, n) index_beginscan_bitmap(i, s, NULL, n)
#elif PG_VERSION_NUM >= 180000
#define BEGIN_IX(h, i, s, n) index_beginscan(h, i, s, NULL, n, 0)
#define BEGIN_BM(i, s, n) index_beginscan_bitmap(i, s, NULL, n)
#else
#define BEGIN_IX(h, i, s, n) index_beginscan(h, i, s, n, 0)
#define BEGIN_BM(i, s, n) index_beginscan_bitmap(i, s, n)
#endif

static char *show(TupleTableSlot *slot)
{
	bool n1, n2; int id = DatumGetInt32(slot_getattr(slot, 1, &n1)); Datum v = slot_getattr(slot, 2, &n2);
	return psprintf("(%d,%s)", id, pnstrdup(TextDatumGetCString(v), 3));
}

/* Read every row, then the slot once more. With `clear`, do what the wrapper will do after false. */
PG_FUNCTION_INFO_V1(slot_after_false);
Datum slot_after_false(PG_FUNCTION_ARGS)
{
	Relation h = table_open(PG_GETARG_OID(0), AccessShareLock), i = index_open(PG_GETARG_OID(1), AccessShareLock);
	TupleTableSlot *slot = table_slot_create(h, NULL); IndexScanDesc s = BEGIN_IX(h, i, GetActiveSnapshot(), 0);
	bool null; int rows = 0; char *r;
	index_rescan(s, NULL, 0, NULL, 0);
	while (index_getnext_slot(s, ForwardScanDirection, slot)) { rows++; (void) slot_getattr(slot, 1, &null); }
	if (PG_GETARG_BOOL(2)) ExecClearTuple(slot);
	r = psprintf("%d row, then %s", rows, TTS_EMPTY(slot) ? "nothing" : show(slot));
	index_endscan(s); ExecDropSingleTupleTableSlot(slot); index_close(i, AccessShareLock); table_close(h, AccessShareLock);
	PG_RETURN_TEXT_P(cstring_to_text(r));
}

/* Ask the index which rows have the key, let another session work, then fetch those rows. */
PG_FUNCTION_INFO_V1(bitmap_then_fetch);
Datum bitmap_then_fetch(PG_FUNCTION_ARGS)
{
	Relation h = table_open(PG_GETARG_OID(0), AccessShareLock), i = index_open(PG_GETARG_OID(1), AccessShareLock);
	Snapshot snap = PG_GETARG_BOOL(3) ? GetActiveSnapshot() : SnapshotSelf; int64 n; bool null, ok; ItemPointerData tid;
	TIDBitmap *tbm = tbm_create(65536, NULL); TupleTableSlot *slot = table_slot_create(h, NULL); ScanKeyData k; IndexScanDesc s; char *r;
	ScanKeyInit(&k, 1, BTEqualStrategyNumber, F_INT4EQ, PG_GETARG_DATUM(2));
	s = BEGIN_BM(i, snap, 1); index_rescan(s, &k, 1, NULL, 0); n = index_getbitmap(s, tbm); index_endscan(s);
	DirectFunctionCall1(pg_advisory_xact_lock_int8, Int64GetDatum(1));	/* wait for the other session */
	ItemPointerSet(&tid, 0, 1);		/* the table never had another row, so this is what the bitmap holds */
	ok = table_tuple_fetch_row_version(h, &tid, snap, slot);
	r = psprintf("%d in the index, then %s", (int) n, ok ? psprintf("k=%d", DatumGetInt32(slot_getattr(slot, 1, &null))) : "no row");
	ExecDropSingleTupleTableSlot(slot); index_close(i, AccessShareLock); table_close(h, AccessShareLock);
	PG_RETURN_TEXT_P(cstring_to_text(r));
}

/* Insert into two indexes, with an IndexInfo for each or one for both. */
PG_FUNCTION_INFO_V1(insert_into_two);
Datum insert_into_two(PG_FUNCTION_ARGS)
{
	Relation h = table_open(PG_GETARG_OID(0), RowExclusiveLock), a = index_open(PG_GETARG_OID(1), RowExclusiveLock), b = index_open(PG_GETARG_OID(2), RowExclusiveLock);
	Datum v = PG_GETARG_DATUM(3), w = PG_GETARG_DATUM(4); bool null = false; ItemPointerData tid;
	IndexInfo *ia = BuildIndexInfo(a), *ib = PG_GETARG_BOOL(5) ? ia : BuildIndexInfo(b);
	ItemPointerSet(&tid, 0, 1);
	index_insert(a, &v, &null, &tid, h, UNIQUE_CHECK_NO, false, ia);
	index_insert(b, &w, &null, &tid, h, UNIQUE_CHECK_NO, false, ib);
	index_close(b, RowExclusiveLock); index_close(a, RowExclusiveLock); table_close(h, RowExclusiveLock);
	PG_RETURN_VOID();
}

/* "Read" block 0 under the lock that a plain SELECT takes. */
PG_FUNCTION_INFO_V1(read_block);
Datum read_block(PG_FUNCTION_ARGS)
{
	Relation h = table_open(PG_GETARG_OID(0), AccessShareLock); bool zero = PG_GETARG_BOOL(1), empty;
	Buffer b = ReadBufferExtended(h, MAIN_FORKNUM, 0, zero ? RBM_ZERO_AND_LOCK : RBM_NORMAL, NULL);
	if (!zero) LockBuffer(b, BUFFER_LOCK_SHARE);
	empty = PageIsNew(BufferGetPage(b));
	UnlockReleaseBuffer(b); table_close(h, AccessShareLock); PG_RETURN_BOOL(empty);
}
