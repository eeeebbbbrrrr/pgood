# proves: RULES-P7: the handle types of 05 section 8 refuse misuses of slots, scans, IndexInfo and buffers (signatures only)
# needs: blood
mkdir -p src; echo 'Package { name: "t", src: "src" }' > package.blood
check() { { cat api.blood; echo "$prog"; } > src/t.blood; blood check . 2>&1; }
good() { prog=$(cat); runs "accepted: $1" check; }
wrong() { prog=$(cat); rejects "$2" "$1" check; }

good "a loop over rows" <<'B'
pub fn w(mut s: IndexScan, mut slot: TableSlot) -> i32 needs { G } fails { Error } {
    let n: i32 = 0
    while G.index_getnext_slot(mut s, .Forward, mut slot)? is .Some(r) { n += G.id(r) }
    n
}
B
wrong type_mismatch "a row used without testing that there is one" <<'B'
pub fn w(mut s: IndexScan, mut slot: TableSlot) -> i32 needs { G } fails { Error } {
    let r = G.index_getnext_slot(mut s, .Forward, mut slot)?
    G.id(r)
}
B
wrong live_view "the previous row after the next call" <<'B'
pub fn w(mut s: IndexScan, mut slot: TableSlot) -> i32 needs { G } fails { Error } {
    let .Some(r) = G.index_getnext_slot(mut s, .Forward, mut slot)? else { return 0 }
    let more = G.index_getnext_slot(mut s, .Forward, mut slot)? is .Some(_)
    if more { 1 } else { G.id(r) }
}
B
good "a found row after the scan has ended, since the slot lends it" <<'B'
fn find(i: Relation, h: Relation, mut slot: TableSlot) -> Option<Row> from { slot } needs { G } fails { Error } {
    let s = G.index_beginscan(h, i)?
    defer G.index_endscan(move s)
    G.index_getnext_slot(mut s, .Forward, mut slot)?
}
pub fn w(i: Relation, h: Relation, mut slot: TableSlot) -> i32 needs { G } fails { Error } {
    match find(i, h, mut slot)? { .Some(row) => G.id(row), .None => 0 }
}
B
good "a bitmap scan with a checked snapshot" <<'B'
pub fn w(i: Relation, s: Snapshot, mut b: Bitmap) -> i64 needs { G } fails { Error } {
    let m = G.mvcc(s)?
    let scan = G.index_beginscan_bitmap(i, m)?
    defer G.index_endscan_bitmap(move scan)
    G.index_getbitmap(mut scan, mut b)?
}
B
wrong type_mismatch "a bitmap scan with an unchecked snapshot" <<'B'
pub fn w(i: Relation, s: Snapshot) -> BitmapScan from { i, s } needs { G } fails { Error } { G.index_beginscan_bitmap(i, s)? }
B
wrong type_mismatch "rows from a bitmap scan" <<'B'
pub fn w(mut s: BitmapScan, mut slot: TableSlot) -> bool needs { G } fails { Error } { G.index_getnext_slot(mut s, .Forward, mut slot)? is .Some(_) }
B
good "build an IndexInfo, insert twice, clean up, close" <<'B'
pub fn w(cx: Context, move i: Relation, h: Relation) needs { G } fails { Error } {
    defer G.index_close(move i)
    let info = G.BuildIndexInfo(cx, i)?
    defer G.index_insert_cleanup(move info)
    let _ = G.index_insert(mut info, h, Tid { v: 1 })?
    let _ = G.index_insert(mut info, h, Tid { v: 2 })?
}
B
wrong linear_not_consumed "an IndexInfo without cleanup" <<'B'
pub fn w(cx: Context, i: Relation, h: Relation) needs { G } fails { Error } {
    let info = G.BuildIndexInfo(cx, i)?
    let _ = G.index_insert(mut info, h, Tid { v: 1 })?
}
B
wrong live_view "an index closed before its IndexInfo" <<'B'
pub fn w(cx: Context, move i: Relation) needs { G } fails { Error } {
    let info = G.BuildIndexInfo(cx, i)?
    G.index_close(move i)
    G.index_insert_cleanup(move info)
}
B
good "lock, read the LSN, unlock, release, flush" <<'B'
pub fn w(mut r: Relation) -> u64 needs { G } fails { Error } {
    let n = one(r)?
    G.FlushRelationBuffers(mut r)?
    n
}
fn one(r: Relation) -> u64 needs { G } fails { Error } {
    let b = G.ReadBufferExtended(r, 0)?
    defer G.ReleaseBuffer(move b)
    let p = G.exclusive(b)?
    defer G.unlock(move p)
    G.lsn(p)
}
B
wrong type_mismatch "the LSN of a page that is only pinned" <<'B'
pub fn w(b: Buffer) -> u64 needs { G } { G.lsn(b) }
B
wrong live_view "a pin dropped while its page is locked" <<'B'
pub fn w(move b: Buffer) needs { G } fails { Error } {
    let p = G.exclusive(b)?
    G.ReleaseBuffer(move b)
    G.unlock(move p)
}
B
wrong live_view "a flush while a buffer of the relation is pinned" <<'B'
pub fn w(mut r: Relation) needs { G } fails { Error } {
    let b = G.ReadBufferExtended(r, 0)?
    defer G.ReleaseBuffer(move b)
    G.FlushRelationBuffers(mut r)?
}
B
# So UnlockReleaseBuffer is not offered: unlock and release are two steps, as above.
wrong live_view "one call that takes the guard and the pin" <<'B'
pub fn w(move b: Buffer) needs { G } fails { Error } {
    let p = G.exclusive(b)?
    G.unlock_release(move p, move b)
}
B
