/* Structs passed and returned by value: how each arrives depends on the processor. */
#include "postgres.h"
#include "habits.h"
#include "structs.h"

static int total;
int key_read(Key key, int *out) { *out = key.a + key.c; return key.b; }
void key_put(Key key, int *from, int **to) { total += key.a; *to = from; }
int *key_pick(Key key, int *list) { return &list[key.a]; }
Wide wide_make(int *from, int n) { Wide w = {{*from, n}}; return w; }
int wide_sum(Wide wide, int *more) { if (more == NULL) return 0; return wide.v[0] + *more; }

static int *pick_first(Key key, int *list) { return list; }
const Pickers pickers[] = {{1, pick_first}, {2, key_pick}};
int *pick_any(const Pickers *p, Key key, int *list) { return p->pick(key, list); }

int uses_keys(int *mine) {
	Key key = {1, 2, 3};
	int n = key_read(key, mine) + wide_sum(wide_make(mine, 4), NULL);
	return n + *pick_any(&pickers[0], key, mine);
}

/* What a struct holds can be kept, as the cell of a list is. */
Node *node_make(Cell first) { Node *n = palloc(sizeof(Node)); n->first = first; n->count = 1; return n; }
int node_note(Crate crate) { return crate.count; }
Pair pair_of(int *a) { Pair p = {a, 1}; return p; }
Tagged tagged_of(int *a) { Tagged t = {1, palloc(4)}; *t.at = *a; return t; }

/* Locks are atomic accesses on some processors. */
void latch_open(Latch *latch) { __atomic_store_n(&latch->taken, 0, __ATOMIC_RELEASE); }
int latch_take(Latch *latch) { return __atomic_exchange_n(&latch->taken, 1, __ATOMIC_SEQ_CST); }
int latch_look(volatile Latch *latch) { return latch->taken; }

/* A bolt is mostly shot without asking; a jar is only ever filled by asking. */
bool bolt_try(Bolt *b) { if (b->state) return false; b->state = 1; return true; }
void bolt_shoot(Bolt *b) { b->state = 1; }
void bolt_draw(Bolt *b) { b->state--; }
bool jar_try(Jar *j) { if (j->state) return false; j->state = 1; return true; }
void jar_pour(Jar *j) { j->state--; }
#define TRIES(n) void bolt_t##n(Bolt *b) { if (bolt_try(b)) bolt_draw(b); } void jar_t##n(Jar *j) { if (jar_try(j)) jar_pour(j); }
#define SHOTS(n) void bolt_a##n(Bolt *b) { bolt_shoot(b); bolt_draw(b); } void bolt_b##n(Bolt *b) { bolt_shoot(b); bolt_draw(b); } \
	void bolt_c##n(Bolt *b) { bolt_shoot(b); bolt_draw(b); } void bolt_d##n(Bolt *b) { bolt_shoot(b); bolt_draw(b); }
TRIES(1) TRIES(2) TRIES(3) TRIES(4) TRIES(5) TRIES(6)
SHOTS(1) SHOTS(2) SHOTS(3) SHOTS(4) SHOTS(5) SHOTS(6)
