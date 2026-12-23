typedef struct Tree { int leaves; struct Tree *next; } Tree;
typedef void (*grow_hook_type) (Tree *tree, const char *why);
extern grow_hook_type grow_hook;
typedef void (*Visit) (Tree *leaf, void *state);
typedef struct Forester {
	int kind;
	Tree *(*plant) (int n);
	void (*prune) (Tree *tree);
	int (*measure) (Tree *tree);
	void (*walk) (Tree *tree, Visit visit, void *state);
} Forester;
extern void standard_grow(Tree *tree, const char *why);
extern void tree_grow(Tree *tree, const char *why);
extern void tree_grow_quietly(Tree *tree);
extern int tree_measure(const Forester *f, Tree *tree);
extern Tree *tree_plant(const Forester *f, int n);
extern void tree_walk(const Forester *f, Tree *tree, Visit visit, void *state);
