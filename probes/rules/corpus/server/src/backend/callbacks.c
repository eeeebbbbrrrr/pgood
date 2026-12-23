/* Postgres calls an extension: through a hook, a table, and a function that is handed on through a table. */
#include "postgres.h"
#include "callbacks.h"
grow_hook_type grow_hook = NULL;
void standard_grow(Tree *tree, const char *why) { tree->leaves += why != NULL; }
void tree_grow(Tree *tree, const char *why) {
	tree->leaves++;
	if (grow_hook) (*grow_hook) (tree, why); else standard_grow(tree, why);
}
void tree_grow_quietly(Tree *tree) { tree_grow(tree, NULL); }
Tree *tree_plant(const Forester *f, int n) { Tree *t = f->plant(n); t->leaves = n; if (f->prune) f->prune(t); return t; }
int tree_measure(const Forester *f, Tree *tree) {
	if (f->measure == NULL) ereport(ERROR, errmsg("trees of kind %d have no size", f->kind));
	return f->measure(tree);
}
void tree_walk(const Forester *f, Tree *tree, Visit visit, void *state) { f->walk(tree, visit, state); }
static Tree *oak_plant(int n) { Tree *t = palloc(sizeof(Tree)); t->leaves = n; t->next = NULL; return t; }
static void oak_walk(Tree *tree, Visit visit, void *state) { Tree here = *tree; visit(&here, state); }
const Forester oak = { 1, oak_plant, NULL, NULL, oak_walk };
