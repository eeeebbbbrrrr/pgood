/* Rules that no code states, only the habits of callers: a page is locked before it is changed, a relation is opened with
 * enough of a lock, an output says something only after a yes. Many callers, because a few show nothing. */
#include "postgres.h"
#include "habits.h"

static int held[100];
static int sizes[100];

void box_lock(int box, int mode) { held[box] = mode; }
int box_take(int id) { ResourceOwnerRemember(CurrentResourceOwner, &held[id]); return sizes[id]; }
void box_give(int box) { ResourceOwnerForget(CurrentResourceOwner, &held[box]); }
void box_change(int box) { sizes[box]++; }
int box_look(int box) { return sizes[box]; }

Rel *rel_open(int id, LOCKMODE mode) { Rel *r = palloc(sizeof(Rel)); r->id = id + mode; ResourceOwnerRemember(CurrentResourceOwner, r); return r; }
void rel_close(Rel *r, LOCKMODE mode) { ResourceOwnerForget(CurrentResourceOwner, r); r->id = mode; pfree(r); }
void rel_insert(Rel *r) { r->rows++; }
int rel_count(Rel *r) { return r->rows; }

bool find_size(int id, int *size) { if (id > 99) return false; *size = sizes[id]; return true; }

/* A table of functions that a handler fills in, and one that is constant. */
static int *first_begin(int *from) { return from; }
static int *second_begin(int *from) { return from + 1; }
static void *made_begin(int n) { return palloc(n); }
Methods *first_handler(void) { Methods *m = palloc(sizeof(Methods)); m->begin = first_begin; return m; }
Methods *second_handler(void) { Methods *m = palloc(sizeof(Methods)); m->begin = second_begin; return m; }
const Makers makers = {1, made_begin};
int *begin_any(Methods *m, int *from) { return m->begin(from); }
void *make_any(const Makers *m, int n) { return m->make(n); }

int lock_0(int id) { int b = box_take(id), n; box_lock(b, BOX_SHARE);
	n = box_look(b);
	box_lock(b, BOX_UNLOCK); box_give(b); return n; }
int lock_1(int id) { int b = box_take(id), n; box_lock(b, BOX_EXCLUSIVE);
	box_change(b); n = box_look(b);
	box_lock(b, BOX_UNLOCK); box_give(b); return n; }
int lock_2(int id) { int b = box_take(id), n; box_lock(b, BOX_SHARE);
	n = box_look(b);
	box_lock(b, BOX_UNLOCK); box_give(b); return n; }
int lock_3(int id) { int b = box_take(id), n; box_lock(b, BOX_EXCLUSIVE);
	box_change(b); n = box_look(b);
	box_lock(b, BOX_UNLOCK); box_give(b); return n; }
int lock_4(int id) { int b = box_take(id), n; box_lock(b, BOX_SHARE);
	n = box_look(b);
	box_lock(b, BOX_UNLOCK); box_give(b); return n; }
int lock_5(int id) { int b = box_take(id), n; box_lock(b, BOX_EXCLUSIVE);
	box_change(b); n = box_look(b);
	box_lock(b, BOX_UNLOCK); box_give(b); return n; }
int lock_6(int id) { int b = box_take(id), n; box_lock(b, BOX_SHARE);
	n = box_look(b);
	box_lock(b, BOX_UNLOCK); box_give(b); return n; }
int lock_7(int id) { int b = box_take(id), n; box_lock(b, BOX_EXCLUSIVE);
	box_change(b); n = box_look(b);
	box_lock(b, BOX_UNLOCK); box_give(b); return n; }
int lock_8(int id) { int b = box_take(id), n; box_lock(b, BOX_SHARE);
	n = box_look(b);
	box_lock(b, BOX_UNLOCK); box_give(b); return n; }
int lock_9(int id) { int b = box_take(id), n; box_lock(b, BOX_EXCLUSIVE);
	box_change(b); n = box_look(b);
	box_lock(b, BOX_UNLOCK); box_give(b); return n; }
int lock_10(int id) { int b = box_take(id), n; box_lock(b, BOX_SHARE);
	n = box_look(b);
	box_lock(b, BOX_UNLOCK); box_give(b); return n; }
int lock_11(int id) { int b = box_take(id), n; box_lock(b, BOX_EXCLUSIVE);
	box_change(b); n = box_look(b);
	box_lock(b, BOX_UNLOCK); box_give(b); return n; }
void insert_0(int id) { Rel *r = rel_open(id, RowExclusiveLock); rel_insert(r); rel_close(r, RowExclusiveLock); }
void insert_1(int id) { Rel *r = rel_open(id, RowExclusiveLock); rel_insert(r); rel_close(r, RowExclusiveLock); }
void insert_2(int id) { Rel *r = rel_open(id, AccessExclusiveLock); rel_insert(r); rel_close(r, AccessExclusiveLock); }
void insert_3(int id) { Rel *r = rel_open(id, RowExclusiveLock); rel_insert(r); rel_close(r, RowExclusiveLock); }
void insert_4(int id) { Rel *r = rel_open(id, RowExclusiveLock); rel_insert(r); rel_close(r, RowExclusiveLock); }
void insert_5(int id) { Rel *r = rel_open(id, AccessExclusiveLock); rel_insert(r); rel_close(r, AccessExclusiveLock); }
void insert_6(int id) { Rel *r = rel_open(id, RowExclusiveLock); rel_insert(r); rel_close(r, RowExclusiveLock); }
int count_0(int id) { Rel *r = rel_open(id, AccessShareLock); int n = rel_count(r); rel_close(r, AccessShareLock); return n; }
int count_1(int id) { Rel *r = rel_open(id, AccessShareLock); int n = rel_count(r); rel_close(r, AccessShareLock); return n; }
int count_2(int id) { Rel *r = rel_open(id, AccessShareLock); int n = rel_count(r); rel_close(r, AccessShareLock); return n; }
int count_3(int id) { Rel *r = rel_open(id, AccessShareLock); int n = rel_count(r); rel_close(r, AccessShareLock); return n; }
int count_4(int id) { Rel *r = rel_open(id, AccessShareLock); int n = rel_count(r); rel_close(r, AccessShareLock); return n; }
int count_5(int id) { Rel *r = rel_open(id, AccessShareLock); int n = rel_count(r); rel_close(r, AccessShareLock); return n; }
void size_0(int id) { int n; if (find_size(id + 0, &n)) box_change(n); }
void size_1(int id) { int n; if (find_size(id + 1, &n)) box_change(n); }
void size_2(int id) { int n; if (find_size(id + 2, &n)) box_change(n); }
void size_3(int id) { int n; if (find_size(id + 3, &n)) box_change(n); }
