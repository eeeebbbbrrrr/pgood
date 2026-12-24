typedef struct Chain { int length; void **items; } Chain;
typedef struct MemoryContextData *MemoryContext;
extern void *MemoryContextAlloc(MemoryContext context, size_t n);
/* It may be another chain afterwards, and it keeps the item. */
extern Chain *chain_append(Chain *chain, void *item);
/* The copy has the items of the original. */
extern Chain *chain_copy(const Chain *chain);
extern void chain_free(Chain *chain);
extern void *chain_first(const Chain *chain);
/* The new pocket is in the coat's list too. */
typedef struct MemoryContextData { void *blocks; } MemoryContextData;
typedef struct Pocket { int size; struct Pocket *next; } Pocket;
typedef struct Coat { Pocket *pockets; } Coat;
extern Pocket *coat_pocket(Coat *coat, int size);
extern Pocket *pocket_in(MemoryContext context, int size);
/* How it is locked depends on the caller. */
extern int box_take_locked(int id, int mode);
/* They ask whether the name is there on one path. Another path reads it, or gives it to what nobody can see; the last asks on all. */
extern int coat_find(const Coat *coat, const char *name);
extern int coat_ask(const Coat *coat, const char *name);
extern int coat_has(const Coat *coat, const char *name);
/* They say that somebody else must have looked, and give it to whoever is behind a pointer. */
extern int coat_sure(const Coat *coat, const char *name, int strict);
extern int coat_through(const Coat *coat, const char *name);
/* Neither reads what is NULL, though clang merges the tests. */
typedef struct Rack { int length; int *sizes; } Rack;
extern Rack *coat_without(Rack *rack, int size);
extern int coat_sizes(int which, int *left, int *right);
/* What a conversion returns is the name again. */
extern int coat_as_number(const Coat *coat, const char *name);
/* Makes what it was not given. */
extern int coat_made(Rack *rack, int size);
/* The first two take no NULL: they say so with a code. The third has nothing to count. */
extern int coat_run(const char *name, int times);
extern Rack *coat_kept(Rack *rack);
extern int coat_run_once(const char *name);
extern int coat_last(const Rack *rack, int before);
/* What they are given is read when the shop opens. Only the sign may be missing. */
typedef struct Shop { Rack *rack; const char *sign; Rack *spare; } Shop;
extern Shop *shop_new(Rack *rack, const char *sign, Rack *spare);
extern int shop_open(Shop *shop);
extern Rack *rack_copy(const Rack *rack);
/* The first moves the sizes. The second leaves new ones in the rack, and the third leaves a new rack where it is told to. */
extern void rack_more(Rack *rack, int size);
extern void rack_init(Rack *rack, int size);
extern int rack_make(int size, Rack **out);
