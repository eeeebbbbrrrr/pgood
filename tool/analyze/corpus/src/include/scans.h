#include "postgres.h"
typedef _Bool bool;
typedef struct Row { int n; int *data; } Row;
typedef struct Walk { int at; int count; Row here; Row *copy; Row *all; int uses; } Walk;
extern Row *walk_next(Walk *w);
extern Row *walk_copy(Walk *w);
extern bool walk_check(Walk *w, Row *r);
extern Row *walk_move(Walk *w);
extern Row *walk_keep(Walk *w);
extern void walk_forget(Walk *w);
extern void walk_count(Walk *w);
