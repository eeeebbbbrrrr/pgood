/* Macros and calls that hide one, as shims. `(0, M)` turns a bitfield or an lvalue into a plain value. */
#include "postgres.h"
#include "access/htup_details.h"
#include "access/relation.h"
#include "fmgr.h"
#include "miscadmin.h"
#include "storage/bufpage.h"
#include "storage/lwlock.h"
#include "utils/rel.h"
#include "utils/syscache.h"
#if __has_include("varatt.h")
#include "varatt.h"
#endif

#define SHIM(name, params, call) uint64 name params { __auto_type v = (0, call); return (uint64) v; }

SHIM(s1, (Page a, OffsetNumber b), PageGetItemId(a, b))
SHIM(s2, (struct varlena *a), VARSIZE_ANY(a))
SHIM(s3, (HeapTupleHeader a), HeapTupleHeaderGetNatts(a))
SHIM(s4, (HeapTuple a, int b, TupleDesc c, bool *d), heap_getattr(a, b, c, d))
SHIM(s5, (HeapTuple a), GETSTRUCT(a))
SHIM(s6, (int a, Datum b), SearchSysCache1(a, b))
SHIM(s7, (Relation a), RelationGetDescr(a))
SHIM(s8, (ItemId a), ItemIdGetOffset(a))
SHIM(s9, (TupleDesc a, int b), TupleDescAttr(a, b))
SHIM(s10, (struct varlena *a), VARATT_IS_EXTERNAL_ONDISK(a))
SHIM(s11, (void), ProcArrayLock)
SHIM(s12, (PG_FUNCTION_ARGS), PG_GETARG_TEXT_PP(0))
void s13(void) { CHECK_FOR_INTERRUPTS(); }

#ifdef CONTROL
uint64 control(ItemId a) { __auto_type v = a->lp_off; return v; }
#endif
#ifdef WRONG
SHIM(wrong, (int a), ItemIdGetOffset(a))
#endif
