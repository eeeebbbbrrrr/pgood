#include "postgres.h"

static sigjmp_buf handler;

int errstart(int level, const char *domain) { return level > 10; }
int errcode(int code) { return 0; }
int errmsg(const char *fmt, ...) { return 0; }
void errfinish(const char *file, int line, const char *func) { siglongjmp(handler, 1); }
void ExceptionalCondition(const char *cond, const char *file, int line) { abort(); }

void *(*allocate) (size_t);
void (*release) (void *);
void *palloc(size_t n) { return allocate(n); }
void pfree(void *p) { release(p); }
struct MemoryContextData;
void *MemoryContextAlloc(struct MemoryContextData *context, size_t n) { return allocate(n); }
