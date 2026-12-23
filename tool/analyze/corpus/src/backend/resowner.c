#include "postgres.h"
struct ResourceOwnerData { void *last; };
struct ResourceOwnerData *CurrentResourceOwner;
void ResourceOwnerRemember(struct ResourceOwnerData *owner, void *value) { owner->last = value; }
void ResourceOwnerForget(struct ResourceOwnerData *owner, void *value) { if (owner->last == value) owner->last = NULL; }
