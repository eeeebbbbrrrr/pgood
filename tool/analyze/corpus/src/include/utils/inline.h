/* Nothing in the server uses these, so only a compilation of the header itself finds them. */
static inline int inline_quiet(int x) { return x + 1; }
static inline void inline_throws(void) { ereport(ERROR, errmsg("from a header")); }
