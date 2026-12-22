# proves: CODEGEN-P1, P3: a deriver sees a function's signature, doc and export name; it cannot take options there or export anything
# needs: blood
runs "the package checks" blood check .
blood run . > got 2>&1
is "sees name, export name, doc, parameters and their options" "name=seven export=dv_seven doc=Adds seven. params=a:false,b:true, fails=0 needs=0" "$(sed -n 1p got)"
is "sees fails and needs" "name=eight export=none doc=Has effects. params=a:false, fails=1 needs=1" "$(sed -n 2p got)"

# Every C symbol comes from an @export that someone wrote.
blood_lib . dv.a
nm -g dv.a 2>/dev/null | awk '$2=="T" {print $3}' | sed 's/^_//' | grep -E '^(dv_|X_for)' > syms
is "only the written @export is a C symbol; the derived functions are not" dv_seven "$(cat syms)"

try() { printf 'namespace dv\n/// Doc.\n%s\n' "$1" > src/more.blood; }
try '@derive(dv.X) @dv.X(immutable: true)
pub fn nine(a: i32) -> i32 { a }'
rejects "options on a function are refused" "not_built_yet" blood check .
try '@derive(dv.X(immutable: true))
pub fn nine(a: i32) -> i32 { a }'
rejects "options inside @derive are refused" "derive_attr" blood check .
try '@pg.fn(immutable)
pub fn nine(a: i32) -> i32 { a }'
rejects "an unknown annotation is refused" "not_built_yet" blood check .
try '@derive(dv.X)
pub fn nine(a: i32) -> i32 { a }'
runs "control: the same function without options is accepted" blood check .
try '@derive(dv.X) @dv.X(immutable: true)
pub struct Nine { pub a: i32 }'
rejects "control: the same options on a struct reach the deriver" "reached the deriver" blood check .
