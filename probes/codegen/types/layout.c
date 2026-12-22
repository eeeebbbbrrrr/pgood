/* The C side of layout.blood: size and alignment of each struct, one line each. */
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#define ONE(name, ...) { typedef struct { __VA_ARGS__ } T; printf("%s %zu %zu\n", name, sizeof(T), _Alignof(T)); }
int main(void)
{
	ONE("small", bool a; int8_t b; uint8_t c;)
	ONE("short", bool a; int16_t b; uint16_t c;)
	ONE("word", int16_t a; int32_t b; uint32_t c; float d;)
	ONE("long", int32_t a; int64_t b; uint64_t c; bool d;)
	ONE("double", bool a; double b; float c;)
	return 0;
}
