# proves: RULES-W13, RULES-P8: a Blood module made from source alone accepts correct programs and refuses misuse, with no Postgres function named by hand
# needs: blood
[ -n "${PG_SOURCES:-}" ] || skip "set PG_SOURCES to one or more built Postgres source trees"
[ "$(echo $PG_SOURCES | wc -w)" -ge 3 ] || skip "give three or more versions: they settle each other's guesses"
. "$PROBES/rules/common/analyzer.sh"
. "$PROBES/bindings/common/common.sh"
generator "$WORK/bindgen"
HEADERS="access/table.h access/tableam.h access/genam.h catalog/indexing.h executor/tuptable.h storage/bufmgr.h utils/syscache.h access/xact.h executor/spi.h"
mkdir -p t/src; echo 'Package { name: "t", src: "src" }' > t/package.blood
check() { { cat "$module"; printf 'pub fn w(%s\n' "$prog" | sed "s/CACHE/$cache/"; } > t/src/t.blood; (cd t && blood check .) 2>&1; }
good() { prog=$(cat); runs "$v accepts: $1" check; }
wrong() { prog=$(cat); rejects "$v refuses: $1" "$2" check; }
gap() { prog=$(cat); runs "$v, a known gap, accepts: $1" check; }                    # misuse that is not caught yet

# Each version alone, then each with the claims about the others.
versions=
for tree in $PG_SOURCES; do
  config=$(ls "$tree"/*/bin/pg_config 2>/dev/null | head -1)
  [ -n "$config" ] || { note "$tree has no installed server in it, so its declarations are unknown"; continue; }
  v=$("$config" --version | sed 's/PostgreSQL //'); v=${v%% *}
  bindings "${config%/pg_config}" "$WORK/pgsys-$v"
  index=$(find "$WORK/pgsys-$v" -name index.txt | head -1)
  analyzer "$tree" -j 4 --declarations "$index" --claims "$v.alone" > "$v.log"; is "$v: the analyzer read all of it" 0 $?
  versions="$versions $v|$tree|$index"
done
for x in $versions; do
  v=${x%%|*}; x=${x#*|}; tree=${x%|*} index=${x#*|} module=$WORK/$v.blood others=
  for y in $versions; do [ "${y%%|*}" = "$v" ] || others="$others --with ${y%%|*}.alone"; done
  analyzer "$tree" -j 4 --declarations "$index" $others $(printf -- '--header %s ' $HEADERS) --blood "$module" --claims "$v.claims" --check > "$v.log"
  is "$v: the analyzer wrote a module" 0 $?
  note "$v: $(grep 'settled by' "$v.log")"
  note "$v: $(grep -E '^[0-9]+ functions' "$v.log" | sed -E 's/ in .*, / made, /; s/:$//')"
  note "$v: core breaks $(awk -F'\t' '$1 == "check" && $2 !~ /^needs/ { c += $5; b += $6 } END { printf "%d of %d", b, c }' "$v.log") claims about a call"

  cache=1; if grep -q '^@derive(Copy) pub struct SysCacheIdentifier' "$module"; then cache='SysCacheIdentifier { v: 1 }'; fi   # an enum from 19 on

  # Correct programs.
  prog='n: i32) -> i32 { n }'; runs "$v: the module is valid" check
  good "open, use, close" <<'B'
oid: u32, f: ForkNumber) -> u32 needs { Transaction } fails { Error } {
    let r = table_open(oid, AccessShareLock {})?
    defer table_close(move r, AccessShareLock {})
    Transaction.RelationGetNumberOfBlocksInFork(r.rel, f)?
}
B
  good "a relation that may be missing" <<'B'
oid: u32) -> bool needs { Transaction } fails { Error } {
    let .Some(r) = try_table_open(oid, AccessShareLock {})? else { return false }
    table_close(move r, NoLock {})
    true
}
B
  good "a lock mode chosen at run time" <<'B'
oid: u32, mode: i32) needs { Transaction } fails { Error } {
    let r = table_open(oid, AnyLock { mode })?
    table_close(move r, AnyLock { mode })
}
B
  good "a catalog row tested, used, released" <<'B'
s: SysScanDesc) -> bool needs { Transaction, Backend } fails { Error } {
    let .Some(t) = Transaction.SearchSysCache1(CACHE, 2)? else { return false }
    defer Transaction.ReleaseSysCache(move t)
    Transaction.systable_recheck_tuple(s, t.tuple)?
}
B
  good "a catalog scan, and its rows" <<'B'
oid: u32, k: ScanKey, cx: Context) -> i32 needs { Transaction } fails { Error } {
    let r = table_open(oid, AccessShareLock {})?
    defer table_close(move r, AccessShareLock {})
    let s = Transaction.systable_beginscan(r.rel, 5, true, .None, 1, .Some(k))?
    defer Transaction.systable_endscan(move s)
    let n: i32 = 0
    while Transaction.systable_getnext(s.sysscan, cx)? is .Some(_) { n += 1 }
    n
}
B
  good "a copy of a catalog row, in a context" <<'B'
cx: Context, s: SysScanDesc) -> bool needs { Transaction } fails { Error } {
    let .Some(t) = Transaction.SearchSysCacheCopy(CACHE, 2, 0, 0, 0, cx)? else { return false }
    Transaction.systable_recheck_tuple(s, t.tuple())?
}
B
  good "insert into a catalog opened with RowExclusiveLock" <<'B'
oid: u32, t: HeapTuple) needs { Transaction } fails { Error } {
    let r = table_open(oid, RowExclusiveLock {})?
    defer table_close(move r, RowExclusiveLock {})
    Transaction.CatalogTupleInsert(r.row_exclusive(), t)?
}
B
  good "insert under a stronger lock than it needs" <<'B'
oid: u32, t: HeapTuple) needs { Transaction } fails { Error } {
    let r = table_open(oid, AccessExclusiveLock {})?
    defer table_close(move r, NoLock {})
    Transaction.CatalogTupleInsert(r.row_exclusive(), t)?
}
B
  good "pin, lock, change, unlock, release" <<'B'
r: Relation) -> u64 needs { Transaction, Backend } fails { Error } {
    let b = Transaction.ReadBuffer(r, 0)?
    defer Transaction.ReleaseBuffer(move b)
    let l = Backend.LockBufferExclusive(mut b)?
    defer Backend.LockBufferUnlockExclusive(move l)
    let _ = Backend.BufferGetBlockNumber(l.share.buffer)?
    Backend.MarkBufferDirty(l)?
    Backend.BufferGetLSNAtomic(l.share)?
}
B
  good "lock again after unlocking" <<'B'
r: Relation) needs { Transaction, Backend } fails { Error } {
    let b = Transaction.ReadBuffer(r, 0)?
    defer Transaction.ReleaseBuffer(move b)
    let l = Backend.LockBufferShare(mut b)?
    Backend.LockBufferUnlockShare(move l)
    let x = Backend.LockBufferExclusive(mut b)?
    Backend.LockBufferUnlockExclusive(move x)
}
B
  good "a buffer strategy made, used and freed" <<'B'
k: BufferAccessStrategyType, cx: Context, r: Relation, f: ForkNumber, m: ReadBufferMode) needs { Transaction, Backend } fails { Error } {
    let s = Backend.GetAccessStrategy(k, cx)?
    if s is .Some(t) { let b = Transaction.ReadBufferExtended(r, f, 0, m, .Some(t.strategy()))?
        Transaction.ReleaseBuffer(move b) }
    Backend.FreeAccessStrategy(move s)
}
B
  good "a loop over the rows of a table" <<'B'
s: TableScanDesc, d: ScanDirection, mut slot: TupleTableSlot, null: bool_pointer) -> i32 needs { Transaction, Backend } fails { Error } {
    let n: i32 = 0
    while Transaction.table_scan_getnextslot(s, d, mut slot)? is .Some(row) { let _ = Backend.slot_getattr(row, 1, null)?
        n += 1 }
    n
}
B
  good "a slot that the executor gave us" <<'B'
slot: TupleTableSlot, null: bool_pointer) needs { Backend } fails { Error } { let _ = Backend.slot_getattr(Backend.slot_is_filled(slot), 1, null)? }
B
  good "a question that needs no transaction" <<'B'
oid: u32) -> bool needs { Backend } { Backend.RelationHasSysCache(oid) }
B
  good "a block number in a redo routine, outside a transaction" <<'B'
b: Buffer) -> u32 needs { Backend } fails { Error } { Backend.BufferGetBlockNumber(b)? }
B

  good "a subtransaction, rolled back if the work in it fails" <<'B'
n: i32) needs { Transaction } fails { Error } {
    let s = Transaction.BeginInternalSubTransaction(.None)?
    { errdefer { try { Transaction.RollbackAndReleaseCurrentSubTransaction(move s)? } catch { _ => {} } }
        Transaction.CommandCounterIncrement()? }
    Transaction.ReleaseCurrentSubTransaction(move s)?
}
B
  good "one that is rolled back if its release fails too" <<'B'
n: i32) needs { Transaction } fails { Error } {
    let s = Transaction.BeginInternalSubTransaction(.None)?
    if Transaction.ReleaseCurrentSubTransaction_or_back(move s) is .Some(back) { Transaction.RollbackAndReleaseCurrentSubTransaction(move back)? }
}
B
  # Which service has it depends on the release: from 18.7 on it can drop portals, which takes a transaction.
  finish=$(awk '/^pub service /{ s = $3 } /^ *fn SPI_finish\(/{ print s; exit }' "$module")
  good "an SPI connection, finished on every path" <<B
q: CString) -> i32 needs { Transaction, Backend } fails { Error } {
    let (_, spi) = Backend.SPI_connect()?
    defer { let _ = try $finish.SPI_finish(move spi) }
    Transaction.CommandCounterIncrement()?
    0
}
B

  # Misuse. The numbers are those of section 1 of the rules document.
  wrong "1 a relation used after table_close" use_after_move <<'B'
oid: u32, f: ForkNumber) -> u32 needs { Transaction } fails { Error } {
    let r = table_open(oid, AccessShareLock {})?
    table_close(move r, AccessShareLock {})
    Transaction.RelationGetNumberOfBlocksInFork(r.rel, f)?
}
B
  wrong "2 a relation never closed" linear_not_consumed <<'B'
oid: u32, f: ForkNumber) -> u32 needs { Transaction } fails { Error } {
    let r = table_open(oid, AccessShareLock {})?
    Transaction.RelationGetNumberOfBlocksInFork(r.rel, f)?
}
B
  wrong "2 a catalog row leaked by an early return" linear_not_consumed <<'B'
n: i32) needs { Transaction, Backend } fails { Error } {
    let .Some(t) = Transaction.SearchSysCache1(CACHE, 2)? else { return }
    if n == 1 { return }
    Transaction.ReleaseSysCache(move t)
}
B
  wrong "a subtransaction left open" linear_not_consumed <<'B'
n: i32) needs { Transaction } fails { Error } { let s = Transaction.BeginInternalSubTransaction(.None)? }
B
  wrong "a subtransaction that is ended only if nothing fails" linear_not_consumed <<'B'
n: i32) needs { Transaction } fails { Error } {
    let s = Transaction.BeginInternalSubTransaction(.None)?
    Transaction.CommandCounterIncrement()?
    Transaction.ReleaseCurrentSubTransaction(move s)?
}
B
  wrong "a subtransaction ended twice" use_after_move <<'B'
n: i32) needs { Transaction } fails { Error } {
    let s = Transaction.BeginInternalSubTransaction(.None)?
    Transaction.ReleaseCurrentSubTransaction(move s)?
    Transaction.RollbackAndReleaseCurrentSubTransaction(move s)?
}
B
  wrong "a release whose failure nobody looks at" linear_not_consumed <<'B'
n: i32) needs { Transaction } fails { Error } {
    let s = Transaction.BeginInternalSubTransaction(.None)?
    let _ = Transaction.ReleaseCurrentSubTransaction_or_back(move s)
}
B
  wrong "an SPI connection never finished" linear_not_consumed <<'B'
n: i32) needs { Backend } fails { Error } { let (_, _) = Backend.SPI_connect()? }
B
  wrong "3 what an index lent, returned after index_close" live_view <<'B'
oid: u32, a: Relation) -> view FmgrInfo from { a } needs { Transaction } fails { Error } {
    let r = index_open(oid, AccessShareLock {})?
    defer index_close(move r, AccessShareLock {})
    Transaction.index_getprocinfo(r.rel, 1, 1)?
}
B
  if grep -q 'fn BufferGetPage(' "$module"; then                                       # a macro before 16
  wrong "3 a page used after its buffer is released" live_view <<'B'
r: Relation, o: Buffer) -> u64 needs { Transaction, Backend } fails { Error } {
    let b = Transaction.ReadBuffer(r, 0)?
    let p = Backend.BufferGetPage(b)
    Transaction.ReleaseBuffer(move b)
    let _ = p
    0
}
B
  fi
  wrong "no relation, for a function that reads through it before it asks" type_mismatch <<'B'
r: Relation, f: ForkNumber, m: ReadBufferMode) needs { Transaction } fails { Error } {
    let b = Transaction.ReadBufferExtended(.None, f, 0, m, .None)?
    Transaction.ReleaseBuffer(move b)
}
B
  wrong "5 a catalog lookup outside a transaction" service_wiring <<'B'
n: i32) -> bool needs { Backend } fails { Error } { Transaction.SearchSysCacheExists(CACHE, 2, 0, 0, 0)? }
B
  wrong "6 a catalog row used without asking whether there is one" type_mismatch <<'B'
s: SysScanDesc) -> bool needs { Transaction, Backend } fails { Error } {
    let t = Transaction.SearchSysCache1(CACHE, 2)?
    defer Transaction.ReleaseSysCache(move t)
    Transaction.systable_recheck_tuple(s, t.tuple)?
}
B
  wrong "a copy given to ReleaseSysCache" type_mismatch <<'B'
cx: Context) needs { Transaction, Backend } fails { Error } {
    let .Some(t) = Transaction.SearchSysCacheCopy(CACHE, 2, 0, 0, 0, cx)? else { return }
    Transaction.ReleaseSysCache(move t)
}
B
  wrong "a relation closed under its scan" live_view <<'B'
oid: u32, k: ScanKey) needs { Transaction } fails { Error } {
    let r = table_open(oid, AccessShareLock {})?
    let s = Transaction.systable_beginscan(r.rel, 5, true, .None, 1, .Some(k))?
    table_close(move r, AccessShareLock {})
    Transaction.systable_endscan(move s)
}
B
  wrong "a scan ended by the function for the other kind" type_mismatch <<'B'
r: Relation, k: ScanKey) needs { Transaction } fails { Error } {
    let s = Transaction.systable_beginscan(r, 5, true, .None, 1, .Some(k))?
    Transaction.systable_endscan_ordered(move s)
}
B
  wrong "a pin never released" linear_not_consumed <<'B'
r: Relation) -> u32 needs { Transaction, Backend } fails { Error } {
    let b = Transaction.ReadBuffer(r, 0)?
    Backend.BufferGetBlockNumber(b)?
}
B
  wrong "9 a row used without asking whether the scan found one" type_mismatch <<'B'
s: TableScanDesc, d: ScanDirection, mut slot: TupleTableSlot, null: bool_pointer) needs { Transaction, Backend } fails { Error } {
    let row = Transaction.table_scan_getnextslot(s, d, mut slot)?
    let _ = Backend.slot_getattr(row, 1, null)?
}
B
  wrong "9 a slot read before anything filled it" type_mismatch <<'B'
slot: TupleTableSlot, null: bool_pointer) needs { Backend } fails { Error } { let _ = Backend.slot_getattr(slot, 1, null)? }
B
  wrong "10 a row used after the next one was fetched into its slot" live_view <<'B'
s: TableScanDesc, d: ScanDirection, mut slot: TupleTableSlot, null: bool_pointer) needs { Transaction, Backend } fails { Error } {
    let .Some(row) = Transaction.table_scan_getnextslot(s, d, mut slot)? else { return }
    let _ = Transaction.table_scan_getnextslot(s, d, mut slot)? is .Some(_)
    let _ = Backend.slot_getattr(row, 1, null)?
}
B
  wrong "13 an insert into a catalog opened with AccessShareLock" trait_impl <<'B'
oid: u32, t: HeapTuple) needs { Transaction } fails { Error } {
    let r = table_open(oid, AccessShareLock {})?
    defer table_close(move r, AccessShareLock {})
    Transaction.CatalogTupleInsert(r.row_exclusive(), t)?
}
B
  wrong "13 an insert that does not say which lock is held" type_mismatch <<'B'
oid: u32, t: HeapTuple) needs { Transaction } fails { Error } {
    let r = table_open(oid, RowExclusiveLock {})?
    defer table_close(move r, RowExclusiveLock {})
    Transaction.CatalogTupleInsert(r.rel, t)?
}
B
  wrong "17 the LSN of a page that is only pinned" type_mismatch <<'B'
b: Buffer) -> u64 needs { Backend } fails { Error } { Backend.BufferGetLSNAtomic(b)? }
B
  wrong "17 a page changed under a share lock" type_mismatch <<'B'
mut b: Buffer) needs { Backend } fails { Error } {
    let l = Backend.LockBufferShare(mut b)?
    defer Backend.LockBufferUnlockShare(move l)
    Backend.MarkBufferDirty(l)?
}
B
  wrong "18 a page locked twice through one pin" live_view <<'B'
mut b: Buffer) needs { Backend } fails { Error } {
    let l = Backend.LockBufferShare(mut b)?
    let x = Backend.LockBufferExclusive(mut b)?
    Backend.LockBufferUnlockExclusive(move x)
    Backend.LockBufferUnlockShare(move l)
}
B
  wrong "a pin released while its page is locked" live_view <<'B'
r: Relation) needs { Transaction, Backend } fails { Error } {
    let b = Transaction.ReadBuffer(r, 0)?
    let l = Backend.LockBufferShare(mut b)?
    Transaction.ReleaseBuffer(move b)
    Backend.LockBufferUnlockShare(move l)
}
B
  wrong "a page left locked" linear_not_consumed <<'B'
mut b: Buffer) needs { Backend } fails { Error } { let l = Backend.LockBufferShare(mut b)?
    let _ = Backend.BufferGetLSNAtomic(l)? }
B
  gap "10 a TID kept across the next step of its scan" <<'B'
s: IndexScanDesc, d: ScanDirection) -> bool needs { Transaction } fails { Error } {
    let a = Transaction.index_getnext_tid(s, d)?
    let _ = Transaction.index_getnext_tid(s, d)? is .Some(_)
    a is .Some(_)
}
B
  gap "16 a flush of a relation opened with a weak lock" <<'B'
oid: u32) needs { Transaction } fails { Error } {
    let r = table_open(oid, AccessShareLock {})?
    defer table_close(move r, AccessShareLock {})
    Transaction.FlushRelationBuffers(r.rel)?
}
B
done
