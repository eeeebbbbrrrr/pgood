#include "postgres.h"
#include "fmgr.h"
#include "access/xact.h"
#include "executor/spi.h"
#include "utils/memutils.h"
#include "utils/builtins.h"
#include "utils/resowner.h"
#if PG_VERSION_NUM >= 160000
#include "varatt.h"
#endif
PG_MODULE_MAGIC;
/* The controls in probe.sh switch these two off. */
#ifndef ABORTS
#define ABORTS GetCurrentTransactionNestLevel()
#endif
#ifndef UNWIND
#define UNWIND
#endif
extern int32 blood_last_trap_code(void); extern const char *blood_last_trap_msg(void);
/* one per live C->Blood entry; linked like PG_exception_stack */
typedef struct Frame { struct Frame *prev; MemoryContext entry_cxt; MemoryContext err_cxt; ResourceOwner owner; int nest; ErrorData *err; int aborted; } Frame;
static Frame *top;
static void catch_error(Frame *f){ if(!f->err_cxt) f->err_cxt=AllocSetContextCreate(f->entry_cxt,"pgood error",ALLOCSET_SMALL_SIZES);
  MemoryContextSwitchTo(f->err_cxt); f->err=CopyErrorData(); FlushErrorState(); f->aborted=ABORTS; }
#define GUARD(body) Frame *f=top; MemoryContext cxt=CurrentMemoryContext; volatile int32 rc=0; if(f->aborted) return 1; \
  PG_TRY(); { body; } PG_CATCH(); { top=f; catch_error(f); MemoryContextSwitchTo(cxt); rc=1; } PG_END_TRY(); return rc
typedef struct { const char *p; uint64 n; } Slice;
int32 pgs_detoast(Datum d, uint64 *slot){ GUARD({ struct varlena *v=PG_DETOAST_DATUM_PACKED(d); Slice *s=palloc(sizeof *s); s->p=VARDATA_ANY(v); s->n=VARSIZE_ANY_EXHDR(v); *slot=(uint64)s; }); }
int32 pgs_palloc(uint64 c, uint64 n, uint64 *p){ GUARD(*p=(uint64)MemoryContextAlloc(c?(MemoryContext)c:CurrentMemoryContext,n)); }
void pgs_copy(uint64 d, const uint8_t *s, size_t n){ memcpy((void*)d,s,n); }
void pgs_set_varsize(uint64 p, uint64 n){ SET_VARSIZE((void*)p,n); }
int32 pgs_cxt_create(uint64 *o){ GUARD(*o=(uint64)AllocSetContextCreate(CurrentMemoryContext,"child",ALLOCSET_DEFAULT_SIZES)); }
int32 pgs_cxt_reset(uint64 c){ GUARD(MemoryContextReset((MemoryContext)c)); }
static int64 deletes; void pgs_cxt_delete(uint64 c){ MemoryContextDelete((MemoryContext)c); deletes++; }
uint64 pgs_cxt_switch(uint64 c){ return (uint64)MemoryContextSwitchTo((MemoryContext)c); }
int32 pgs_spi_exec(const uint8_t *s, size_t n, uint64 *rows){ GUARD({ SPI_connect(); SPI_execute(pnstrdup((char*)s,n),false,0); *rows=SPI_processed; SPI_finish(); }); }
int32 pgs_sub_begin(void){ GUARD({ BeginInternalSubTransaction(NULL); MemoryContextSwitchTo(cxt); }); }
int32 pgs_sub_commit(void){ GUARD({ ReleaseCurrentSubTransaction(); MemoryContextSwitchTo(cxt); CurrentResourceOwner=f->owner; }); }
int32 pgs_sub_abort(void){ if(top->aborted>=GetCurrentTransactionNestLevel()) top->aborted=0; GUARD({ RollbackAndReleaseCurrentSubTransaction(); MemoryContextSwitchTo(cxt); CurrentResourceOwner=f->owner; }); }
void pgs_note(void){}
static void enter(Frame *f){ f->prev=top; f->entry_cxt=CurrentMemoryContext; f->err_cxt=NULL; f->owner=CurrentResourceOwner; f->nest=GetCurrentTransactionNestLevel(); f->err=NULL; f->aborted=0; top=f; }
static void leave(Frame *f, int32 rc){
  bool trapped=blood_last_trap_code()!=0; char *m=NULL;
  top=f->prev; MemoryContextSwitchTo(f->entry_cxt);
  if(trapped) m=pstrdup(blood_last_trap_msg());
  rc=rc||f->aborted; if((trapped||rc) UNWIND && GetCurrentTransactionNestLevel()>f->nest){ while(GetCurrentTransactionNestLevel()>f->nest) RollbackAndReleaseCurrentSubTransaction();
    MemoryContextSwitchTo(f->entry_cxt); CurrentResourceOwner=f->owner; }
  if(trapped) ereport(ERROR,(errcode(ERRCODE_INTERNAL_ERROR),errmsg("Blood %s",m)));
  if(rc) ReThrowError(f->err);
  if(f->err_cxt) MemoryContextDelete(f->err_cxt); }
#define FN(name,conv) extern int32 pgx_##name(uint64,uint64*); PG_FUNCTION_INFO_V1(name); Datum name(PG_FUNCTION_ARGS){ Frame f; uint64 o=0; int32 rc; enter(&f); rc=pgx_##name(PG_GETARG_DATUM(0),&o); leave(&f,rc); return (Datum)o; }
FN(greet,) FN(child,) FN(guarded,) FN(run,) FN(trap,) FN(swallow,)
PG_FUNCTION_INFO_V1(deletes_n); Datum deletes_n(PG_FUNCTION_ARGS){ PG_RETURN_INT64(deletes); }
PG_FUNCTION_INFO_V1(nest_level); Datum nest_level(PG_FUNCTION_ARGS){ PG_RETURN_INT64(GetCurrentTransactionNestLevel()); }
