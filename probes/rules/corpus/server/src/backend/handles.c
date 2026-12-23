/* A handle that a resource owner remembers, and what callers do with it. */
#include "postgres.h"

typedef struct Thing { int id; int size; } Thing;
typedef struct ResourceOwnerData *ResourceOwner;
extern ResourceOwner CurrentResourceOwner;
extern void ResourceOwnerRemember(ResourceOwner owner, void *value);
extern void ResourceOwnerForget(ResourceOwner owner, void *value);

Thing *thing_open(int id) { Thing *t = palloc(sizeof(Thing)); if (id < 0) ereport(ERROR, errmsg("no thing")); t->id = id; t->size = 8 * id; ResourceOwnerRemember(CurrentResourceOwner, t); return t; }
Thing *thing_try_open(int id) { return id == 0 ? NULL : thing_open(id); }
void thing_close(Thing *t) { ResourceOwnerForget(CurrentResourceOwner, t); pfree(t); }
int *thing_size(Thing *t) { return &t->size; }

int user_one(void) { Thing *t = thing_open(1); int n = *thing_size(t); thing_close(t); return n; }
int user_two(void) { Thing *t = thing_open(2); int n = *thing_size(t); thing_close(t); return n; }
int user_three(int id) { Thing *t = thing_try_open(id); int n; if (t == NULL) return 0; n = *thing_size(t); thing_close(t); return n; }
