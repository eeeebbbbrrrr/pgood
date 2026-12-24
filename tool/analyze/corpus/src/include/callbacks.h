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
	int (*girth) (Tree *tree);
} Forester;
extern void standard_grow(Tree *tree, const char *why);
extern void tree_grow(Tree *tree, const char *why);
extern void tree_grow_quietly(Tree *tree);
extern int tree_measure(const Forester *f, Tree *tree);
extern Tree *tree_plant(const Forester *f, int n);
extern void tree_walk(const Forester *f, Tree *tree, Visit visit, void *state);
extern int tree_girth(int kind, Tree *tree);
extern void tree_put(Tree *tree, int *where);
static inline void tree_mark(Tree *tree, int *where) { tree_put(tree, where); }
/* Called while a transaction is aborted too, so it must not raise an error. */
typedef void (*tidy_hook_type) (int committed);
extern tidy_hook_type tidy_hook;
/* Each event has its own answer: before the end an error is still allowed. */
typedef enum { TIDY_DONE, TIDY_GIVEN_UP, TIDY_BEFORE, TIDY_BEFORE_HELPER } TidyEvent;
typedef void (*TidyCallback) (TidyEvent event, void *arg);
extern void register_tidy(TidyCallback callback, void *arg);
/* Called at the end of a process, but core works in a transaction there. */
typedef void (*LastCallback) (int code);
extern void at_last(LastCallback function);
extern void last_words(void);
/* A step holds one of a table's functions, or something else at the same place: a test of that is none of the function. */
typedef struct Climber { int kind; int (*up) (Tree *tree); int (*down) (Tree *tree); int (*rest) (Tree *tree); } Climber;
typedef struct Step { int what; union { int (*go) (Tree *tree); Tree *rest; } d; } Step;
extern void step_choose(const Climber *climber, int up, Step *step);
extern int step_take(Step *step, Tree *tree);
extern int climber_rests(const Climber *climber, Tree *tree);
