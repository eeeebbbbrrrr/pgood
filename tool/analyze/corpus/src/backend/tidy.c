#include "postgres.h"
#include "callbacks.h"
tidy_hook_type tidy_hook = NULL;
static void tidy(int committed) { if (tidy_hook) tidy_hook(committed); }
void CommitTransaction(void) { tidy(1); }
void AbortTransaction(void) { tidy(0); }
