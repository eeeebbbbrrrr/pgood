#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct Plain { uint32_t a, b; int32_t c; } Plain;
typedef struct Rec { void *p; int x; int (*f)(int); struct Rec *next; } Rec;

int cr_is_null(void *p) { return p == NULL; }
int cr_nothing(void **out) { return 1; }
int cr_clear(void **out) { *out = NULL; return 0; }
void *cr_null(void) { return NULL; }

/* A record parameter arrives as an address, not by value. */
int cr_sum(const Plain *p) { return p->a + p->b + p->c; }
int cr_set(Plain *p) { p->a = 9; return 0; }
Plain cr_make(uint32_t a) { Plain p = {a, 2, -3}; return p; }
int cr_sum_by_value(Plain p) { return p.a + p.b + p.c; }

static Rec rec = {NULL, 7, NULL, &rec};
uint64_t cr_rec(void) { return (uint64_t) &rec; }
void *cr_global = NULL;

/* A char above 127 is negative where char is signed. As uint8 it is the same everywhere. */
int cr_char(uint8_t c) { return (char) c == (char) 200; }
uint8_t cr_char_back(void) { return (uint8_t) (char) 200; }
