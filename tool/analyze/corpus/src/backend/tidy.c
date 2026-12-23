#include "postgres.h"
#include "callbacks.h"
tidy_hook_type tidy_hook = NULL;
static TidyCallback registered = NULL;
static void *registered_arg = NULL;
static LastCallback last = NULL;
int is_helper, ended;
void register_tidy(TidyCallback callback, void *arg) { registered = callback; registered_arg = arg; }
void at_last(LastCallback function) { last = function; }
static void tidy(int committed) { if (tidy_hook) tidy_hook(committed); }
static void tell(TidyEvent event) { if (registered) registered(event, registered_arg); }
void close_files(void) { ended = 1; }
void StartTransactionCommand(void) { ended = 0; }
void CommitTransaction(void) { tell(is_helper ? TIDY_BEFORE_HELPER : TIDY_BEFORE); close_files(); tidy(1); tell(TIDY_DONE); }
void AbortTransaction(void) { close_files(); tidy(0); tell(TIDY_GIVEN_UP); }
void shmem_exit(int code) { if (last) last(code); }
