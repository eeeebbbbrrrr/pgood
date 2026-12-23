/* A server in miniature: just enough of Postgres's names for the analyzer to read. */
#include <setjmp.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include "pg_config.h"

#define ERROR 21
#define WARNING 19
extern int errstart(int level, const char *domain);
extern int errcode(int code);
extern int errmsg(const char *fmt, ...);
extern void errfinish(const char *file, int line, const char *func);
#define ereport(level, ...) \
	do { \
		if (errstart(level, NULL)) { __VA_ARGS__; errfinish(__FILE__, __LINE__, __func__); } \
		if ((level) >= ERROR) __builtin_unreachable(); \
	} while (0)

extern void ExceptionalCondition(const char *cond, const char *file, int line) __attribute__((noreturn));
#define Assert(c) do { if (!(c)) ExceptionalCondition(#c, __FILE__, __LINE__); } while (0)

extern void *palloc(size_t n);
extern void pfree(void *p);
extern void helper_in_port(int x);
