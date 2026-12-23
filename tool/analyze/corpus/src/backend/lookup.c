#include "postgres.h"
#include "utils/lookup.h"

int (*probe)(int where, struct Key *key);
int look_first(void) { return look(1, NULL) + 1; }
int look_second(int n) { return look(n, NULL) * 2; }
int look_third(int n) { return look(n + 3, NULL) - n; }
