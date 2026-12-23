/* Two inline functions, one above the other. A file that always passes NULL gets copies of both without the argument, so
 * only the last of them shows the NULL. */
struct Key;
extern int (*probe)(int where, struct Key *key);
static inline int look_below(int where, struct Key *key) { return probe(where, key); }
static inline int look(int where, struct Key *key) { return look_below(where, key); }
