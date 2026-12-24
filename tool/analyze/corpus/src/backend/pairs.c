/* Something begins and ends though no function returns it or takes it. Only the callers show that the two belong together. */
#include "postgres.h"
#include "pairs.h"
int dive_depth, gate_owner, lamp, pump, valve;
int work(int x) { if (x < 0) ereport(ERROR, errmsg("negative")); return x + 1; }

void dive_begin(int deep) { if (deep < 0) ereport(ERROR, errmsg("too high")); dive_depth++; }
void dive_commit(int fast) { if (!fast && dive_depth > 9) ereport(ERROR, errmsg("too deep")); dive_depth--; }
void dive_rollback(void) { dive_depth--; valve = 0; }
int dive_plain(int x) { dive_begin(1); x = work(x); dive_commit(1); return x; }
int dive_twice(int x) { dive_begin(1); dive_begin(1); x = work(x); dive_commit(0); if (x > 3) dive_rollback(); else dive_commit(1); return x; }
int dive_guarded(int x) {
	sigjmp_buf here;
	dive_begin(1);
	if (sigsetjmp(here, 0) == 0) { x = work(x); dive_commit(0); }
	else dive_rollback();
	return x;
}

/* The answer says whether it began. */
_Bool gate_try(int owner) { if (gate_owner != 0) return 0; gate_owner = owner; return 1; }
int gate_enter(int owner) { if (gate_owner != 0) ereport(ERROR, errmsg("taken")); gate_owner = owner; return owner * 2; }
void gate_leave(void) { gate_owner = 0; }
int gate_one(int x) { if (!gate_try(1)) return 0; x = work(x); gate_leave(); return x; }
int gate_two(int x) { if (gate_try(2)) { x = work(x); gate_leave(); } return x; }
int gate_three(int x) { x += gate_enter(3); gate_leave(); return x; }

/* Nothing to do outside of a dive, and it says so. It asks before anything else. */
int dive_look(int x) { if (dive_depth == 0) return -1; return work(x); }
int dive_look_twice(int x) { if (x < 0) return -2; return dive_look(x) + work(x); }
int dive_with_looks(int x) { dive_begin(1); x = dive_look(x) + dive_look_twice(x); dive_commit(1); return x; }

/* A lock that the rollback gives back as well. */
void lock_valve(void) { valve = 1; }
void unlock_valve(void) { valve = 0; }
int valve_one(int x) { lock_valve(); x = work(x); unlock_valve(); return x; }
int valve_two(int x) { lock_valve(); if (x > 5) x = work(x); unlock_valve(); return x; }

/* Half of the callers leave it on: that is no duty. */
void lamp_on(void) { lamp = 1; }
void lamp_off(void) { lamp = 0; }
int lamp_one(int x) { lamp_on(); x = work(x); lamp_off(); return x; }
int lamp_two(int x) { lamp_on(); return work(x); }

/* One caller alone. */
void pump_start(void) { pump = 1; }
void pump_stop(void) { pump = 0; }
int pump_one(int x) { pump_start(); x = work(x); pump_stop(); return x; }
/* clang drops the argument that this file never varies. */
#include "callbacks.h"
void tree_forget(Tree *tree) { tree_mark(tree, NULL); }
void tree_forget_next(Tree *tree) { tree_mark(tree->next, NULL); }
