/* See README. */
#pragma once
#ifndef PGOOD_UNKNOWN_SIZE
#define PGOOD_UNKNOWN_SIZE 1
#endif
#define PGOOD_UNKNOWN(name) typedef struct name { char unknown[PGOOD_UNKNOWN_SIZE]; } name
