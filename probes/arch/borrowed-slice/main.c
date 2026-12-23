#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

uint64_t vw_sum(uint64_t), vw_at(uint64_t, uint64_t);
bool vw_same_address(uint64_t);
int blood_last_trap_code(void);

static struct { const void *p; uint64_t n; } slot;
uint64_t c_slice_of(uint64_t d) { slot.p = (void *) d; slot.n = strlen((char *) d); return (uint64_t) &slot; }
uint64_t c_addr_of(const uint8_t *p, size_t n) { return (uint64_t) p; }

int main(void)
{
	uint64_t abc = (uint64_t) "ABC", empty = (uint64_t) "";
	printf("sum %d, empty %d, ", (int) vw_sum(abc), (int) vw_sum(empty));
	printf("same address %d, ", vw_same_address(abc));
	printf("last byte %d trap %d, ", (int) vw_at(abc, 2), blood_last_trap_code() != 0);
	vw_at(abc, 3);
	printf("past the end trap %d\n", blood_last_trap_code() != 0);
	return 0;
}
