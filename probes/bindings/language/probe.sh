# proves: bindings 5.1, 5.4, 6.1, 6.2, 6.3, 6.5: the language rules that shape generated code, each with the form that works
# needs: blood
mkdir -p src; echo 'Package { name: "p", src: "src", ffi: Ffi { symbols: ["getpid", "p_*"], common: Link { c_sources: ["m.c"] } } }' > package.blood
echo 'long words[8]; void *p_words(void) { return words; } struct T { void *f; } p_table(void) { struct T t = {0}; return t; }' > m.c
source() { { echo 'namespace p'; cat; } > src/p.blood; }                        # the program, on stdin
accepts() { local l=$1; source; runs "$l" blood test --release; }               # accepts LABEL
refuses() { local l=$1 w=$2; source; rejects "$l" "$w" blood test --release; }  # refuses LABEL TEXT

# Opaque types
refuses "an opaque type that is not Copy spoils records that point to it" "invalid_copy" <<'E2'
@repr(C) pub struct Opaque { priv o: u8 }
@derive(Copy) @repr(C) pub struct Holder { pub p: std.ffi.MutPtr<Opaque> }
test "t" { let h = Holder { p: std.ffi.MutPtr.null() }
    let i = h
    assert h.p.is_null() && i.p.is_null() }
E2
accepts "an opaque type that is Copy does not" <<'E2'
@derive(Copy) @repr(C) pub struct Opaque { priv o: u8 }
@derive(Copy) @repr(C) pub struct Holder { pub p: std.ffi.MutPtr<Opaque> }
test "t" { let h = Holder { p: std.ffi.MutPtr.null() }
    let i = h
    assert h.p.is_null() && i.p.is_null() }
E2

# Function pointers in records. All three forms can be read and written through a pointer.
callback() { cat <<E2
@derive(Copy) @repr(C) pub struct Table { pub f: $1 }
extern service C {
    fn words() -> u64 = "p_words";
    fn table() -> Table = "p_table";
}
test "t" { provide { std.Unsafe, C } { let p = std.ffi.MutPtr.from_raw<Table>(C.words())
    p.write(p.read())
    let t = $3
    assert $2 } }
E2
}
for from in 'p.read()' 'C.table()'; do
  callback 'std.ffi.CFn<fn(i32) -> i32>' 't.f.is_null()' "$from" | accepts "a bare function pointer field, from $from"
done
callback 'Option<std.ffi.CFn<fn(i32) -> i32>>' 't.f is .None' 'p.read()' | accepts "an Option of one, from p.read()"
callback 'std.ffi.MutPtr<fn(i32) -> i32>' 't.f.is_null()' 'p.read()' | accepts "a pointer to a function type, from p.read()"
callback 'Option<std.ffi.CFn<fn(i32) -> i32>>' 't.f is .None' 'C.table()' | refuses "but C cannot return a record with an Option of one" "unsupported effects"
callback 'std.ffi.MutPtr<fn(i32) -> i32>' 't.f.is_null()' 'C.table()' | refuses "nor one with a pointer to a function type" "unsupported effects"

# Unions
union() { cat <<E2
@derive(Copy) @repr(C) pub struct Tail { pub n: i32$1 }
@derive(Copy) @repr(C, union) pub struct U { pub t: Tail, pub w: i64 }
extern service C { fn words() -> u64 = "p_words"; }
test "t" { provide { std.Unsafe, C } { let p = std.ffi.MutPtr.from_raw<U>(C.words())
    $2
    assert p.read().t.n == 0 } }
E2
}
union ', pub rest: [i32; 0]' '' | accepts "a union with a zero-length array inside can be read"
union ', pub rest: [i32; 0]' 'p.write(U { w: 0 })' | refuses "but not built" "no plain C data"
union '' 'p.write(U { w: 0 })' | accepts "without the array it can be"
accepts "@align gives a record C's alignment after its flexible array is dropped" <<'E2'
@derive(Copy) @repr(C) pub struct Bare { pub n: i32 }
@derive(Copy) @align(8) @repr(C) pub struct Aligned { pub n: i32 }
test "t" { assert std.mem.size_of<Bare>() == 4
    assert std.mem.size_of<Aligned>() == 8 && std.mem.align_of<Aligned>() == 8 }
E2

# Enums as integers
tags() { cat <<E2
$1
pub const T_List: Tag = $2
priv fn name(t: Tag) -> str { match t { T_List => "list", _ => "other" } }
test "t" { assert name(T_List) == "list" }
E2
}
tags '@derive(Copy, Eq) @repr(transparent) pub struct Tag { pub v: u32 }' 'Tag { v: 1 }' | refuses "a constant of a distinct type is not a pattern" "unsupported_pattern"
tags 'pub type Tag = u32 where self <= 0xffffffff' 1 | refuses "nor is one of a refined type" "unsupported_pattern"
accepts "a constant of an integer type is" <<'E2'
pub const T_List: u32 = 1
priv fn name(t: u32) -> str { match t { T_List => "list", _ => "other" } }
test "t" { assert name(T_List) == "list" }
E2

# Node bases
refuses "one generic trait for all bases is ambiguous" "ambiguous_impl" <<'E2'
@derive(Copy) pub struct Expr { pub t: u32 }
@derive(Copy) pub struct Plan { pub t: u32 }
@derive(Copy) pub struct Var { pub t: u32 }
pub trait Extends<B> { }
impl Extends<Expr> for Var { }
impl Extends<Plan> for Var { }
priv fn up<B, T: Extends<B>>(x: T) -> u32 { 1 }
test "t" { assert up<Expr, Var>(Var { t: 1 }) == 1 }
E2

# Names
named() { cat <<E2
@derive(Copy) @repr(C) pub struct r#String { pub n: u32 }
priv fn n(s: $1) -> u32 { s.n }
test "t" { assert n(r#String { n: 1 }) == 1 }
E2
}
named String | refuses "String in a signature is a hint, not a name" '`String` is `str`'
named 'r#String' | accepts "r#String is a name"
refuses "a test shares the namespace of functions" "duplicate_definition" <<'E2'
pub fn cast() -> u32 { 1 }
test "cast" { assert cast() == 1 }
E2

# Services
bundle() { cat <<E2
pub extern service S { fn pid() -> i32 = "getpid"; }
pub bundle Raw = { std.Unsafe, S }
priv fn f() -> bool needs { Raw } { S.pid() > 0 }
test "t" { provide { $1 } { assert f() } }
E2
}
bundle "Raw" | refuses "a bundle holding std.Unsafe can be needed but not provided" "unsupported construct: provide"
bundle "std.Unsafe, S" | accepts "its members can be provided"

# The manifest's symbols
symbol() { sed "s/p_\*/$1/" package.blood > m; cp package.blood keep; cp m package.blood; }
unlisted() { echo '@export("p_body") pub fn body() -> i32 { 1 }'; echo 'test "t" { assert body() == 1 }'; }
unlisted | accepts "an exported name covered by the manifest"
symbol "q_*"; unlisted | refuses "an exported name that is not" "ffi.symbols does not admit C symbol p_body"; cp keep package.blood
symbol "*_body"; unlisted | refuses "a wildcard at the front matches nothing" "does not admit C symbol p_body"; cp keep package.blood

# Field pointers
source <<'E2'
@derive(Copy) @repr(C) pub struct R { pub a: i32, pub b: i32 }
test "t" { provide { std.Unsafe } { let p = std.ffi.MutPtr.null<R>()
    assert std.ffi.MutPtr.from_raw<i32>(p.byte_add(4).raw()).raw() == 4 } }
E2
rejects "a field of a null pointer traps when it is formed" "null" blood test --release
sed -i.bak 's/p.byte_add(4).raw()/p.raw() + 4/' src/p.blood; rm src/p.blood.bak
runs "control: plain addition gives a small address that is not null" blood test --release
