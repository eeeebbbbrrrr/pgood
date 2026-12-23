/* The build gives this file an option that no other file gets, as Postgres does with -msse4.2. */
#ifndef OWN_FLAG
#error "the build's own option for this file is missing"
#endif
int quiet_own_flag(void) { return OWN_FLAG; }
