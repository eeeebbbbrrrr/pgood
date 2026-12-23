# proves: F7: C names work unchanged as type, namespace and companion names
# needs: blood
runs "a hook type, an accessor and a callback companion under their C names" blood test .
# control: a namespace and a type of one name are fine, two types are not
sed 's/^pub struct plannerPrev/pub struct planner/' src/api.blood > api.tmp; mv api.tmp src/api.blood
rejects "control: two types of one name" duplicate_definition blood check .
