#include <stdint.h>
#include <stdio.h>
static int limit = 1000;
int32_t c_guc_int(uint32_t slot) { return limit; }
int32_t c_count(const uint8_t *sql, uint64_t n, int64_t *out) { *out = 7; return 0; }
uint64_t c_text(const uint8_t *b, uint64_t n) { return 0; }
int32_t c_open(uint32_t oid, int32_t lock, void **p) { return 1; }
int32_t c_close(void *p, int32_t lock) { return 1; }
int64_t geo_body_grid(int32_t), geo_body_places(void);
int main(void) {
  printf("limit %d: %lld rows\n", limit, (long long) geo_body_grid(31));
  limit = 960; printf("limit %d: %lld rows\n", limit, (long long) geo_body_grid(31));
  printf("places %lld\n", (long long) geo_body_places());
}
