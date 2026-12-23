#include "scans.h"
#include "callbacks.h"
/* Each call overwrites the row that the one before returned. */
Row *walk_next(Walk *w) {
	if (w->at >= w->count) return NULL;
	w->here.n = w->at;
	w->here.data = w->all[w->at++].data;
	return &w->here;
}
/* Each call frees the row that the one before returned. */
Row *walk_copy(Walk *w) {
	if (w->copy) pfree(w->copy);
	w->copy = palloc(sizeof(Row));
	*w->copy = w->all[w->at++];
	return w->copy;
}
/* Frees what walk_copy returned, but it is given that row, so whoever calls it goes on using it. */
bool walk_check(Walk *w, Row *r) { if (w->copy && w->copy != r) { pfree(w->copy); w->copy = NULL; } return r->n > 0; }
/* Only moves on: the row before stays where it is. */
Row *walk_move(Walk *w) { return &w->all[w->at++]; }
/* The first call fills it, the others return the same. */
Row *walk_keep(Walk *w) { if (w->copy == NULL) w->copy = palloc(sizeof(Row)); return w->copy; }
/* Frees what walk_copy returned, and is called after it. */
void walk_forget(Walk *w) { if (w->copy) pfree(w->copy); w->copy = NULL; }
/* Writes to the walk, where no result comes from. */
void walk_count(Walk *w) { w->uses++; }

int walk_users(Walk *w) {
	Row *r;
	int n = 0;
	while ((r = walk_next(w)) != NULL) n += r->n;
	while ((r = walk_copy(w)) != NULL) if (walk_check(w, r)) n += r->n;
	r = walk_move(w);
	walk_count(w);
	n += r->n + walk_move(w)->n;
	r = walk_copy(w);
	n += r->n;
	walk_forget(w);
	return n;
}
extern void StartTransactionCommand(void);
static void drop_all(int code) { StartTransactionCommand(); }
void last_words(void) { at_last(drop_all); }
