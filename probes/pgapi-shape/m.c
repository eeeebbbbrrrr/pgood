#include <stdint.h>
#include <stdio.h>
static struct { int32_t rc; uint64_t att; } rel = { 7, 0 };
static int closed, started;
int32_t sh_table_open(uint32_t o, int32_t m, uint64_t *r) { if (o == 1) return 1; *r = (uint64_t) &rel; return 0; }
int32_t sh_table_close(uint64_t r, int32_t m) { closed++; return 0; }
int32_t sh_exec_start(uint64_t q, int32_t f) { started += f; return 0; }
int32_t sh_get_rel_name(uint32_t o, uint64_t *r) { *r = 0; return 0; }
int32_t ext_body_refcount(uint32_t, int32_t *), ext_body_start(uint64_t, uint64_t, int32_t);
int main(void) { int32_t v = 0; int a = ext_body_refcount(5, &v), b = ext_body_refcount(1, &v), c = ext_body_start(1, 2, 3);
  printf("rc=%d value=%d closed=%d; failure rc=%d; hook rc=%d started=%d\n", a, v, closed, b, c, started); }
