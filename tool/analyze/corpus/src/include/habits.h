typedef int LOCKMODE;
#define AccessShareLock 1
#define RowExclusiveLock 3
#define AccessExclusiveLock 8
#define BOX_UNLOCK 0
#define BOX_SHARE 1
#define BOX_EXCLUSIVE 2
typedef _Bool bool;
#define true 1
#define false 0
typedef struct Rel { int id; int rows; } Rel;
typedef struct Methods { int kind; int *(*begin) (int *from); } Methods;
typedef struct Makers { int kind; void *(*make) (int n); } Makers;
typedef struct ResourceOwnerData *ResourceOwner;
extern ResourceOwner CurrentResourceOwner;
extern void ResourceOwnerRemember(ResourceOwner owner, void *value);
extern void ResourceOwnerForget(ResourceOwner owner, void *value);
