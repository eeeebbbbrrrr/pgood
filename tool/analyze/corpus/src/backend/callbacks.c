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
static int oak_girth(Tree *tree) { return tree->leaves; }
const Forester oak = { 1, oak_plant, NULL, NULL, oak_walk, oak_girth };
static const Forester *const kinds[] = { &oak, &oak };
/* The table goes through a local copy. */
static Forester forester_of(int kind) { return *kinds[kind]; }
int tree_girth(int kind, Tree *tree) { Forester f = forester_of(kind); return f.girth(tree); }
void tree_put(Tree *tree, int *where) { if (where) *where = tree->leaves; }
void tree_marks(Tree *tree) { int here, there; tree_mark(tree, &here); tree_mark(tree, &there); tree->leaves = here + there; }
static int oak_up(Tree *tree) { return tree->leaves; }
static int oak_down(Tree *tree) { return -tree->leaves; }
static int oak_rest(Tree *tree) { return tree->leaves; }
const Climber on_oak = { 1, oak_up, oak_down, oak_rest };
/* clang makes one load of the two, and chooses its address. */
void step_choose(const Climber *climber, int up, Step *step) { step->what = up; if (up) step->d.go = climber->up; else step->d.go = climber->down; }
int step_take(Step *step, Tree *tree) {
	if (step->what > 1) { if (step->d.rest) return 0; return 1; }
	return step->d.go(tree);
}
/* The assertion is about an argument, and so about the member that is handed in. */
static int rest(int (*how) (Tree *tree), Tree *tree) { Assert(how != NULL); return tree ? how(tree) : 0; }
int climber_rests(const Climber *climber, Tree *tree) { return rest(climber->rest, tree); }
