/* Where results come from and where arguments go. */
#include "postgres.h"

typedef struct Node { struct Node *next; int value; } Node;
Node *all;					/* not static, or clang would see that nothing sets it */

Node *null_direct(int x) { return x ? all : NULL; }
Node *null_passed_on(int x) { return null_direct(x); }
Node *null_is_an_error(int x) { Node *n = null_direct(x); if (n == NULL) ereport(ERROR, errmsg("no node")); return n; }
Node *null_read_through(int x) { Node *n = null_direct(x); n->value++; return n; }

Node *new_node(int v) { Node *n = palloc(sizeof(Node)); n->value = v; return n; }
Node *new_or_null(int v) { return v ? new_node(v) : NULL; }
Node *old_or_new(int v) { return v ? new_node(v) : all; }

void keep_in(Node *item, Node *list) { list->next = item; }
void keep_global(Node *item) { keep_in(item, all); }
int keep_local(Node *item) { Node here; keep_in(item, &here); return here.next->value; }
void free_it(Node *old) { if (old) pfree(old); }
