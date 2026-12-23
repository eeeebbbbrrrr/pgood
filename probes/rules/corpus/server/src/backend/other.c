#include "postgres.h"

static void check(int x) { if (x < 0) ereport(ERROR, errmsg("negative")); }
void throws_static(int x) { check(x); }
#include "fragment.c"
