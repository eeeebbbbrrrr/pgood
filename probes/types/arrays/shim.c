#include "shim.h"
FN(fsum, "v") FN(isum, "v") FN(fsum_owned, "v")

/* x := grow(x, v). "unpack" counts the calls that got a read-only array and had to copy it. */
PG_FUNCTION_INFO_V1(grow);
Datum grow(PG_FUNCTION_ARGS)
{
	Datum d = PG_GETARG_DATUM(0);
	ExpandedArrayHeader *e;
	int at;
	if (!VARATT_IS_EXTERNAL_EXPANDED_RW(DatumGetPointer(d))) n.unpack++;
	e = DatumGetExpandedArray(d);
	deconstruct_expanded_array(e);
	at = e->nelems + 1;
	PG_RETURN_DATUM(array_set_element(EOHPGetRWDatum(&e->hdr), 1, &at, PG_GETARG_DATUM(1), false, -1, 8, true, TYPALIGN_DOUBLE));
}
