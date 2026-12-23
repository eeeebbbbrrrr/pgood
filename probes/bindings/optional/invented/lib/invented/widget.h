/* An external library that no one has. */
#pragma once
#include <invented/base.h>
typedef struct wdg_widget { int colour; struct wdg_widget *next; } wdg_widget;
typedef struct wdg_id { long long v[2]; } __attribute__((aligned(16))) wdg_id;
typedef enum wdg_colour { WDG_RED = 3, WDG_BLUE } wdg_colour;
enum wdg_shape { WDG_ROUND };
#define WDG_MAX 5
#define WDG_WIDE 1
#define WDG_PACKED __attribute__((packed))
#define WDG_NOTHROW __attribute__((nothrow))
#define WDG_VERSION(a, b) ((a) * 100 + (b))
#define WDG_NOW WDG_VERSION(2, 1)
/* No header of Postgres mentions these. */
typedef struct wdg_unwanted { int x; } wdg_unwanted;
static inline int wdg_unwanted_function(wdg_unwanted *u) { return u->x; }
extern int wdg_unwanted_global;
#define WDG_UNWANTED 9
