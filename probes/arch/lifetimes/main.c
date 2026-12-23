#include <stdint.h>
#include <stdio.h>
#include <string.h>
/* Contexts are numbers, texts are slots that remember their context. Deleted memory is overwritten, never reused. */
struct text { uint64_t cx, n; char b[64]; };
static struct { const char *p; uint64_t n; } sl[64];
static struct text t[64]; static int nt, ncx = 1, dead[64], stale;
uint64_t c_child(uint64_t p) { return ++ncx; }
uint64_t c_text(uint64_t cx, const uint8_t *b, size_t n) { struct text *x = &t[nt++]; x->cx = cx; x->n = n; memcpy(x->b, b, n); return (uint64_t) x; }
static void use(struct text *x) { if (dead[x->cx]) stale++; }
uint64_t c_length(uint64_t d) { struct text *x = (void *) d; use(x); return x->n; }
uint64_t c_slice(uint64_t d) { struct text *x = (void *) d; int i = x - t; use(x); sl[i].p = x->b; sl[i].n = x->n; return (uint64_t) &sl[i]; }
void c_reset(uint64_t cx) { for (int i = 0; i < nt; i++) if (t[i].cx == cx) memset(t[i].b, '#', 64), t[i].n = 77; dead[cx] = 1; }
void c_delete(uint64_t cx) { c_reset(cx); }
uint64_t go(uint64_t);
int main(void) { uint64_t r = go(1); printf("result %llu, stale reads %d\n", (unsigned long long) r, stale); return 0; }
