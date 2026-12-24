#include "postgres.h"
#include "habits.h"
#include "ties.h"
static Chain *chain_new(int n) { Chain *c = palloc(sizeof(Chain)); c->length = n; c->items = palloc(n * sizeof(void *)); return c; }
Chain *chain_append(Chain *chain, void *item) {
	if (chain == NULL) chain = chain_new(1);
	else { void **more = palloc((chain->length + 1) * sizeof(void *)); memcpy(more, chain->items, chain->length * sizeof(void *)); pfree(chain->items); chain->items = more; chain->length++; }
	chain->items[chain->length - 1] = item;
	return chain;
}
Chain *chain_copy(const Chain *chain) { Chain *c = chain_new(chain->length); memcpy(c->items, chain->items, chain->length * sizeof(void *)); return c; }
void chain_free(Chain *chain) { pfree(chain->items); pfree(chain); }
void *chain_first(const Chain *chain) { return chain->items[0]; }
Pocket *coat_pocket(Coat *coat, int size) { Pocket *p = palloc(sizeof(Pocket)); p->size = size; p->next = coat->pockets; coat->pockets = p; return p; }
Pocket *pocket_in(MemoryContext context, int size) { Pocket *p = MemoryContextAlloc(context, sizeof(Pocket)); p->size = size; return p; }
extern int box_take(int id);
extern void box_lock(int box, int mode);
int box_take_locked(int id, int mode) { int b = box_take(id); box_lock(b, mode); return b; }
/* As SPI_fnumber does. */
static int named(const Pocket *p, const char *name) { if (name == NULL) return 0; return p->size == name[0]; }
int coat_find(const Coat *coat, const char *name) { for (Pocket *p = coat->pockets; p; p = p->next) if (named(p, name)) return p->size; return -name[0]; }
extern int elsewhere(const char *name);
int coat_ask(const Coat *coat, const char *name) { return named(coat->pockets, name) ? 1 : elsewhere(name); }
int coat_has(const Coat *coat, const char *name) { return named(coat->pockets, name) || (name != NULL && name[0] == 'x'); }
int coat_sure(const Coat *coat, const char *name, int strict) { if (!strict) return named(coat->pockets, name); Assert(name != NULL); return elsewhere(name); }
typedef struct Finder { int (*find) (const char *name); } Finder;
static int find_first(const char *name) { return name[0]; }
static Finder finder = {find_first};
Finder *the_finder = &finder;
int coat_through(const Coat *coat, const char *name) { return named(coat->pockets, name) || the_finder->find(name); }
static Rack *cut_out(Rack *rack, int *size) { rack->length--; *size = 0; return rack; }
Rack *coat_without(Rack *rack, int size) {
	for (int i = 0, *at; (at = (rack != NULL && i < rack->length) ? &rack->sizes[i] : NULL) != NULL; i++) if (*at == size) return cut_out(rack, at);
	return rack;
}
int coat_sizes(int which, int *left, int *right) {
	for (int i = 0; i < which; i++) {
		if (left) { *left = elsewhere("left"); if (!*left) continue; if (!right) return 1; if (i == 3) { *right = *left; return 1; } }
		if (right) { *right = elsewhere("right"); if (*right) return 1; if (left) *left = 0; }
	}
	return 0;
}
static inline unsigned long as_number(const char *name) { return (unsigned long) name; }
extern int elsewhere_by_number(unsigned long number);
int coat_as_number(const Coat *coat, const char *name) { return named(coat->pockets, name) ? 1 : elsewhere_by_number(as_number(name)); }
int coat_made(Rack *rack, int size) { if (rack == NULL) rack = palloc(sizeof(Rack)); rack->sizes = NULL; elsewhere("made"); return rack->length + size; }
int coat_result;
int coat_run(const char *name, int times) { if (name == NULL || times < 0) return -6; return elsewhere(name); }
Rack *coat_kept(Rack *rack) { if (rack == NULL || rack->length != 7) { coat_result = -6; return NULL; } coat_result = 0; return rack; }
int coat_run_once(const char *name) { return coat_run(name, 1); }
int coat_last(const Rack *rack, int before) { if (rack == NULL || before == 0) return -2; for (int i = before - 1; i >= 0; i--) if (rack->sizes[i]) return i; return -2; }
Rack *rack_copy(const Rack *rack) { Rack *new; if (rack == NULL) return NULL; new = palloc(sizeof(Rack)); *new = *rack; return new; }
Shop *shop_new(Rack *rack, const char *sign, Rack *spare) { Shop *shop = palloc(sizeof(Shop)); shop->rack = rack_copy(rack); shop->sign = sign; shop->spare = spare; return shop; }
int shop_open(Shop *shop) { return shop->rack->length + (shop->sign ? elsewhere("sign") : 0) + shop->spare->length; }
int shop_try(void) { Shop *shop = shop_new(NULL, NULL, NULL); return shop->sign != NULL; }
void rack_more(Rack *rack, int size) { int *more = palloc((rack->length + 1) * sizeof(int)); memcpy(more, rack->sizes, rack->length * sizeof(int)); more[rack->length++] = size; pfree(rack->sizes); rack->sizes = more; }
void rack_init(Rack *rack, int size) { rack->length = 1; rack->sizes = palloc(sizeof(int)); rack->sizes[0] = size; }
int rack_make(int size, Rack **out) { Rack *rack; if (size < 0) return -1; rack = palloc(sizeof(Rack)); rack_init(rack, size); *out = rack; return 0; }
