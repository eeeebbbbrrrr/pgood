#include "postgres.h"
void helper_in_port(int x) { if (x > 9) ereport(ERROR, errmsg("too large")); }
