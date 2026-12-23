/* What a header of Postgres could do with an external library. */
#ifndef ZZ_INVENTED_H
#define ZZ_INVENTED_H
#include <invented/widget.h>
#include <invented/late.h>

/* Known whatever wdg_widget is, except for the fields that name it. */
typedef struct ZzPointer
{
	char		before;
	wdg_widget *widget;
	int			(*callback) (wdg_widget *w, int x);
	wdg_widget *(*maker) (void);
	wdg_base   *pair[2];
	int			after;
} ZzPointer;
typedef struct ZzPlain { int a; } ZzPlain;
#define ZZ_PLAIN 7

/* Size or members unknown. */
typedef struct ZzValue { char c; wdg_id id; int after; } ZzValue;
typedef struct ZzHolder { ZzValue v; int n; } ZzHolder;
struct ZzTagged { wdg_base b; };
typedef struct ZzSized
{
#define ZZ_INSIDE 8
	int			a[WDG_MAX];
	int			b;
} ZzSized;
typedef struct ZzEnum { wdg_colour c; enum wdg_shape s; } ZzEnum;
#define ZZ_LIMIT WDG_MAX
typedef wdg_id ZzAlias;
typedef struct ZzAliased { ZzAlias a; } ZzAliased;

/* C accepts these three without the library, and is wrong. */
typedef struct ZzChoice
{
	int			a;
#ifdef WDG_WIDE
	int64		wide;
#endif
	int			b;
} ZzChoice;
#if defined(USE_ASSERT_CHECKING) || defined(WDG_WIDE)
#define ZZ_CHOSEN 1
#else
#define ZZ_CHOSEN 2
#endif
struct ZzPacked { char a; int b; } WDG_PACKED;

/* This one is an error in the preprocessor. */
#if WDG_VERSION(2, 0) <= WDG_NOW
typedef struct ZzNew { int a; } ZzNew;
#endif

/* Points at records that are left out or not. */
typedef struct ZzFar { ZzHolder *holder; struct ZzTagged *tagged; int n; } ZzFar;

static inline int zz_plain(ZzPlain *p) { return p->a; }
static inline int zz_far(ZzFar *f) { return f->n; }
static inline int zz_widget(wdg_widget *w) { return w != 0; }
static inline int zz_id(wdg_id id) { return (int) id.v[0]; }
static inline int zz_holder(ZzHolder *h) { return h != 0; }
static inline int zz_size(ZzPlain *p) { return p->a + sizeof(ZzValue); }
static inline int zz_red(void) { return WDG_RED; }
static inline int zz_calls(void) { return zz_red(); }
static inline int zz_forward(enum wdg_shape *s) { return s != 0; }
static inline int zz_attribute(void) WDG_NOTHROW;
static inline int zz_attribute(void) { return 1; }

/* Declared by a system header, but only later: zz_later.h includes it. */
static inline int zz_late(wordexp_t *w) { return w != 0; }
#endif
