#include "frame.h"
#include "access/parallel.h"
PG_MODULE_MAGIC;

int		probe_rows;
double	probe_ratio;
bool	probe_loud;
static char *probe_dir;
static int64 changes;
static char seen[512];

extern int32 x_check_dir(const char *s, size_t n), x_read(void), x_scoped(int32);

size_t sh_dir_len(void) { return strlen(probe_dir); }
void sh_dir_copy(uint8 *to, size_t n) { memcpy(to, probe_dir, n); }
void sh_reject(const uint8 *m, size_t mn, const uint8 *h, size_t hn)
{ GUC_check_errmsg("%.*s", (int) mn, (const char *) m); GUC_check_errhint("%.*s", (int) hn, (const char *) h); }
int32 sh_boom(void) { GUARD(ereport(ERROR, (errcode(ERRCODE_DIVISION_BY_ZERO), errmsg("boom")))); }
int32 sh_begin(void) { return NewGUCNestLevel(); }
void sh_end(int32 level) { if (!top->aborted) AtEOXact_GUC(true, level); }
int32 sh_change(const uint8 *n, size_t nn, const uint8 *v, size_t vn, bool scoped)
{
	GUARD(set_config_option(pnstrdup((const char *) n, nn), pnstrdup((const char *) v, vn), PGC_USERSET, PGC_S_SESSION,
							scoped ? GUC_ACTION_SAVE : GUC_ACTION_SET, true, 0, false));
}
void sh_seen(const uint8 *s, size_t n) { snprintf(seen, sizeof seen, "%.*s", (int) n, (const char *) s); }

/* Runs where there may be no transaction and no frame, so nothing here may raise. */
static bool check_dir(char **v, void **extra, GucSource source)
{
	int32 rc = x_check_dir(*v, strlen(*v));
	if (blood_last_trap_code()) { GUC_check_errmsg("the check failed: Blood %s", blood_last_trap_msg()); return false; }
	return rc == 0;
}
/* No Blood: it may run during abort. It only says that something changed. */
static void assigned(int v, void *extra) { changes++; }

PG_FUNCTION_INFO_V1(read_all);
Datum read_all(PG_FUNCTION_ARGS) { ENTRY(x_read()); PG_RETURN_TEXT_P(cstring_to_text(psprintf("%s worker=%d", seen, IsParallelWorker()))); }
PG_FUNCTION_INFO_V1(scoped);
Datum scoped(PG_FUNCTION_ARGS) { ENTRY(x_scoped(PG_GETARG_INT32(0))); PG_RETURN_TEXT_P(cstring_to_text(seen)); }
PG_FUNCTION_INFO_V1(change_count);
Datum change_count(PG_FUNCTION_ARGS) { int64 n = changes; changes = 0; PG_RETURN_INT64(n); }
/* The control: what a pointer kept across a SET shows. */
PG_FUNCTION_INFO_V1(stale_dir);
Datum stale_dir(PG_FUNCTION_ARGS)
{
	volatile char *p; char was;
	/* The value from before the transaction is kept for a rollback. The one after it is not. */
	(void) set_config_option("probe.dir", "/first", PGC_USERSET, PGC_S_SESSION, GUC_ACTION_SET, true, 0, false);
	p = probe_dir; was = p[1];
	(void) set_config_option("probe.dir", "/another/and/longer/one", PGC_USERSET, PGC_S_SESSION, GUC_ACTION_SET, true, 0, false);
	PG_RETURN_BOOL(p != probe_dir && p[1] != was);
}
void _PG_init(void)
{
	DefineCustomIntVariable("probe.rows", "", "", &probe_rows, 10, 0, 100, PGC_USERSET, 0, NULL, assigned, NULL);
	DefineCustomRealVariable("probe.ratio", "", "", &probe_ratio, 0.5, 0, 1, PGC_USERSET, 0, NULL, NULL, NULL);
	DefineCustomBoolVariable("probe.loud", "", "", &probe_loud, false, PGC_USERSET, 0, NULL, NULL, NULL);
	DefineCustomStringVariable("probe.dir", "", "", &probe_dir, "/default", PGC_USERSET, 0, check_dir, NULL, NULL);
}
