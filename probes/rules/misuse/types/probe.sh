# proves: RULES-P7: types and signatures refuse misuses of slots, scans, snapshots, IndexInfo, buffers and lock modes, with no check at run time (signatures only)
# needs: blood
mkdir -p src; echo 'Package { name: "t", src: "src" }' > package.blood
check() { { cat api.blood; echo "$prog"; } > src/t.blood; blood check . 2>&1; }
good() { prog=$(cat); runs "accepted: $1" check; }
wrong() { prog=$(cat); rejects "$2" "$1" check; }

good "a loop over rows that says what a recheck means" <<'B'
pub fn w(mut s: IndexScan, mut slot: TableSlot) -> i32 needs { G } fails { Error } {
    let n: i32 = 0
    while G.index_getnext_slot(mut s, .Forward, mut slot)? is .Some(f) { match f { .Exact(r) => { n += G.id(r) }, .Recheck(r) => { if G.id(r) == 7 { n += 7 } } } }
    n
}
B
wrong type_mismatch "a row used without testing that there is one" <<'B'
pub fn w(mut s: IndexScan, mut slot: TableSlot) -> i32 needs { G } fails { Error } {
    let r = G.index_getnext_slot(mut s, .Forward, mut slot)?
    G.id(r)
}
B
wrong type_mismatch "a row used without asking whether it needs a recheck" <<'B'
pub fn w(mut s: IndexScan, mut slot: TableSlot) -> i32 needs { G } fails { Error } {
    let .Some(r) = G.index_getnext_slot(mut s, .Forward, mut slot)? else { return 0 }
    G.id(r)
}
B
wrong live_view "the previous row after the next call" <<'B'
pub fn w(mut s: IndexScan, mut slot: TableSlot) -> i32 needs { G } fails { Error } {
    let .Some(.Exact(r)) = G.index_getnext_slot(mut s, .Forward, mut slot)? else { return 0 }
    let more = G.index_getnext_slot(mut s, .Forward, mut slot)? is .Some(_)
    if more { 1 } else { G.id(r) }
}
B
good "a found row after the scan has ended, since the slot lends it" <<'B'
fn find(i: RelationRef, h: RelationRef, mut slot: TableSlot) -> Option<Found> from { slot } needs { G } fails { Error } {
    let s = G.index_beginscan(h, i)?
    defer G.index_endscan(move s)
    G.index_getnext_slot(mut s, .Forward, mut slot)?
}
pub fn w(i: RelationRef, h: RelationRef, mut slot: TableSlot) -> i32 needs { G } fails { Error } {
    match find(i, h, mut slot)? { .Some(.Exact(row)) => G.id(row), _ => 0 }
}
B

good "fetch the row of each TID" <<'B'
pub fn w(mut s: IndexScan, mut slot: TableSlot) -> i32 needs { G } fails { Error } {
    let n: i32 = 0
    while G.index_getnext_tid(mut s, .Forward)? is .Some(t) { if G.index_fetch_heap(s, move t, mut slot)? is .Some(_) { n += 1 } }
    n
}
B
wrong type_mismatch "fetch without testing that there is a TID" <<'B'
pub fn w(mut s: IndexScan, mut slot: TableSlot) -> bool needs { G } fails { Error } {
    let t = G.index_getnext_tid(mut s, .Forward)?
    G.index_fetch_heap(s, move t, mut slot)? is .Some(_)
}
B
wrong live_view "fetch with the TID of an earlier step" <<'B'
pub fn w(mut s: IndexScan, mut slot: TableSlot) -> bool needs { G } fails { Error } {
    let .Some(t) = G.index_getnext_tid(mut s, .Forward)? else { return false }
    let _ = G.index_getnext_tid(mut s, .Forward)? is .Some(_)
    G.index_fetch_heap(s, move t, mut slot)? is .Some(_)
}
B
wrong use_after_move "fetch twice for one TID" <<'B'
pub fn w(mut s: IndexScan, mut slot: TableSlot) -> bool needs { G } fails { Error } {
    let .Some(t) = G.index_getnext_tid(mut s, .Forward)? else { return false }
    let _ = G.index_fetch_heap(s, move t, mut slot)? is .Some(_)
    G.index_fetch_heap(s, move t, mut slot)? is .Some(_)
}
B

good "a bitmap scan with the active snapshot" <<'B'
pub fn w(cx: Context, i: RelationRef, mut b: Bitmap) -> i64 needs { G } fails { Error } {
    let m = G.GetActiveSnapshot(cx)?
    let scan = G.index_beginscan_bitmap(i, m)?
    defer G.index_endscan_bitmap(move scan)
    G.index_getbitmap(mut scan, mut b)?
}
B
wrong type_mismatch "a bitmap scan with SnapshotSelf" <<'B'
pub fn w(cx: Context, i: RelationRef, mut b: Bitmap) -> i64 needs { G } fails { Error } {
    let scan = G.index_beginscan_bitmap(i, G.SnapshotSelf(cx))?
    defer G.index_endscan_bitmap(move scan)
    G.index_getbitmap(mut scan, mut b)?
}
B
wrong type_mismatch "rows from a bitmap scan" <<'B'
pub fn w(mut s: BitmapScan, mut slot: TableSlot) -> bool needs { G } fails { Error } { G.index_getnext_slot(mut s, .Forward, mut slot)? is .Some(_) }
B

good "build an IndexInfo, insert twice, clean up, close" <<'B'
pub fn w(cx: Context, index: u32, h: RelationRef) needs { G } fails { Error } {
    let i = table_open(index, RowExclusive {})?
    defer table_close(move i)
    let info = BuildIndexInfo(cx, i)?
    defer index_insert_cleanup(move info)
    let _ = index_insert(mut info, h, Tid { v: 1 })?
    let _ = index_insert(mut info, h, Tid { v: 2 })?
}
B
wrong trait_impl "an insert into an index opened with AccessShare" <<'B'
pub fn w(cx: Context, index: u32, h: RelationRef) needs { G } fails { Error } {
    let i = table_open(index, AccessShare {})?
    defer table_close(move i)
    let info = BuildIndexInfo(cx, i)?
    defer index_insert_cleanup(move info)
    let _ = index_insert(mut info, h, Tid { v: 1 })?
}
B
wrong linear_not_consumed "an IndexInfo without cleanup" <<'B'
pub fn w(cx: Context, i: Relation<RowExclusive>, h: RelationRef) needs { G } fails { Error } {
    let info = BuildIndexInfo(cx, i)?
    let _ = index_insert(mut info, h, Tid { v: 1 })?
}
B
wrong live_view "an index closed before its IndexInfo" <<'B'
pub fn w(cx: Context, move i: Relation<RowExclusive>) needs { G } fails { Error } {
    let info = BuildIndexInfo(cx, i)?
    table_close(move i)
    index_insert_cleanup(move info)
}
B
good "FormIndexDatum with an IndexInfo that borrows the EState" <<'B'
pub fn w(move info: IndexInfo<RowExclusive>, move e: EState, r: Row) -> i64 needs { G } fails { Error } {
    defer G.FreeExecutorState(move e)
    let p = use_estate(move info, e)
    defer G.finish_prepared(move p)
    G.FormIndexDatum(mut p, r)?
}
B
wrong live_view "an EState freed before the IndexInfo that uses it" <<'B'
pub fn w(move info: IndexInfo<RowExclusive>, move e: EState) needs { G } {
    let p = use_estate(move info, e)
    G.FreeExecutorState(move e)
    G.finish_prepared(move p)
}
B

good "lock, read the LSN, mark dirty, unlock, release, flush" <<'B'
pub fn w(mut r: Relation<AccessExclusive>) -> u64 needs { G } fails { Error } {
    let n = one(get(r))?
    G.FlushRelationBuffers(mut r)?
    n
}
fn one(r: RelationRef) -> u64 needs { G } fails { Error } {
    let b = G.ReadBufferExtended(r, 0)?
    defer G.ReleaseBuffer(move b)
    let p = G.exclusive(mut b)?
    defer G.unlock(move p)
    G.MarkBufferDirty(mut p)?
    G.lsn(p) + G.block(b).to_u64()
}
B
wrong type_mismatch "a flush under a weaker lock" <<'B'
pub fn w(mut r: Relation<RowExclusive>) needs { G } fails { Error } { G.FlushRelationBuffers(mut r)? }
B
wrong live_view "a flush while a buffer of the relation is pinned" <<'B'
pub fn w(mut r: Relation<AccessExclusive>) needs { G } fails { Error } {
    let b = G.ReadBufferExtended(get(r), 0)?
    defer G.ReleaseBuffer(move b)
    G.FlushRelationBuffers(mut r)?
}
B
wrong type_mismatch "the LSN of a page that is only pinned" <<'B'
pub fn w(b: Buffer) -> u64 needs { G } { G.lsn(b) }
B
wrong type_mismatch "marking a page dirty under a share lock" <<'B'
pub fn w(mut p: SharedPage) needs { G } fails { Error } { G.MarkBufferDirty(mut p)? }
B
wrong live_view "locking a page twice through one pin" <<'B'
pub fn w(mut b: Buffer) needs { G } fails { Error } {
    let one = G.share(mut b)?
    defer G.unshare(move one)
    let two = G.exclusive(mut b)?
    G.unlock(move two)
}
B
wrong live_view "a pin dropped while its page is locked" <<'B'
pub fn w(move b: Buffer) needs { G } fails { Error } {
    let p = G.exclusive(mut b)?
    G.ReleaseBuffer(move b)
    G.unlock(move p)
}
B
# So UnlockReleaseBuffer is not offered: unlock and release are two steps, as above.
wrong live_view "one call that takes the guard and the pin" <<'B'
pub fn w(move b: Buffer) needs { G } fails { Error } {
    let p = G.exclusive(mut b)?
    G.unlock_release(move p, move b)
}
B
# A limit: Blood sees two pins, not one page.
good "limit: locking a page twice through two pins" <<'B'
pub fn w(r: RelationRef) needs { G } fails { Error } {
    let a = G.ReadBufferExtended(r, 0)?
    defer G.ReleaseBuffer(move a)
    let b = G.ReadBufferExtended(r, 0)?
    defer G.ReleaseBuffer(move b)
    let one = G.exclusive(mut a)?
    defer G.unlock(move one)
    let two = G.exclusive(mut b)?
    G.unlock(move two)
}
B
