# 04. Code generation and SQL schema

How an author marks SQL-visible items, what the tool generates from the marks, and how that becomes a control file, an install script and upgrade scripts. Serves R2, R8 and R12, with R9 and R10 as constraints. Builds on [00-architecture.md](00-architecture.md).

**Evidence.** Blood 0.0.19, source at commit `ffbc467`; pgrx 0.20.1; Postgres 15.19, 16.15, 17.11, 18.6 and 19rc1. Paths are relative to those repositories. **RAN**: compiled and executed, macOS arm64 only. **VERIFIED**: read at the cited symbol. **ASSUMED**: has a probe in section 16. `C1` and up are short for `CODEGEN-P1` and up; the programs are in [`probes/codegen`](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/codegen), and `probes/run codegen` runs them all.

No generator exists yet. Where this document says generated code ran, the code was written by hand in the shape the generator will emit.

## 0. Decisions

| # | Decision | Section |
|---|---|---|
| G1 | A source generator writes the exports. Blood derives cannot, and do not need to. | 1 |
| G2 | Annotations are data for the tool. A misspelled or misplaced one is an error, never ignored. | 2 |
| G3 | The tool never resolves a type name. It pastes the author's spelling into files that open **the author's namespace**, and Blood resolves it. | 4 |
| G4 | SQL types come from a pure trait, `pgood.SqlType`, evaluated by a small host program. The extension library is not needed, linked or loaded. | 4 |
| G5 | That program runs **before** glue is generated. Its answers choose the conversion code. | 4, 5 |
| G6 | C is a generated entry point with one conversion per SQL type. Every check and every other conversion is in Blood. | 5 |
| G7 | A symbol that any supported SQL may name always exists in the library. If there is no code for it, it is a **tombstone** that raises an error. | 6 |
| G8 | A type is two graph nodes, shell and definition. The graph is then acyclic, and a cycle is an author error. | 8 |
| G9 | Each release commits a schema snapshot. Upgrade scripts are proved by comparing catalogs. That check is built first; drafting scripts from snapshot differences comes later. | 11 |
| G10 | Test functions never appear in the install script. | 12 |

## 1. Can a Blood derive do what `#[pg_extern]` does?

`#[pg_extern]` produces three things: an exported wrapper, a `pg_finfo_` function and metadata.

| Needed | Derive | Evidence |
|---|---|---|
| See parameters, types, `fails`, `needs`, docs, export name | yes | `FnSig` in `std/meta.blood`. A deriver printed the export name, arity and doc of an `@export` function (C1, RAN) |
| Accept options such as `immutable` on a function | **no** | `@dv.X(immutable: true)` above a function is `not_built_yet`, even for an option the deriver declares. The same option is accepted on a parameter or a struct (C1, RAN) |
| Emit an exported function | **no** | A library with two derived functions had one C symbol, from the only written `@export` (C1, RAN). The trace is below |
| Emit C, for `PG_FUNCTION_INFO_V1` | **no** | `OutKind` in `compiler/def.blood` is `Impl, Fn, Layer, Enum, Struct, Const` |
| Emit metadata | partly | a derived function can return a string, as `@derive(abi.C)` does (`pkg/abi/bridge_derive.blood`) |

The trace for exports, VERIFIED:

1. A deriver returns `DerivePlan.Define` or `Item.Fn` (`std/meta.blood`). Neither has a field for attributes or an export name. `FnSig.export_name` exists, but only as input.
2. `generate_define` in `compiler/eval/plan.blood` builds a fresh `FnSig` from the plan and passes it to `plan_define_done`.
3. `plan_function` there builds the `blood.DefFn`. It does not set `export_name`, whose default in `compiler/def.blood` is `None`. Derived constants set `export_name: Option.None` explicitly (`plan_const_item`).
4. Only the resolver sets a written export name (`item_export`, called from `compiler/resolve/items_more.blood`).

So derives fail on two independent counts, options and exports. Adding only one upstream would not remove the generator, because the C entry point must also come from somewhere.

**Alternatives**

| Option | Verdict |
|---|---|
| Derives alone | Impossible, as above. |
| Derive for metadata, generator for exports | Rejected. Two mechanisms must agree, and the option syntax still has to be stripped. |
| Author writes the `@export` and C | Rejected as the default. It remains possible with `@pg.fn(raw)`. |
| **External generator** | **Chosen.** The rest of this document. |

Derives stay useful for ordinary Blood traits on author types, such as `Eq`, `bind.Pack` and `std.Json`.

## 2. The annotation language

### 2.1 Grammar

```text
annotation = "@pg." name [ "(" [ arg { "," arg } [ "," ] ] ")" ]
arg        = flag | key ":" value | value        // a value without a key, as in @pg.sql_file("x.sql")
value      = string | integer | float | "true" | "false" | path | "[" [ arg { "," arg } [ "," ] ] "]"        // [Point, table: "places"]
path       = ident { "." ident }
string     = Blood string, raw string or """ block, WITHOUT interpolation: "$" is a plain character
```

- A `path` names a Blood item. It resolves in this order: an annotated item in the same namespace, a full path, then a `name:` given to an `@pg.sql` block. No match, or two, is an error.
- Several annotations may precede one item. Order does not matter.
- A repeated key, an unknown key, a wrong value type or an annotation on the wrong kind of item is an error at the author's position. For unknown names the tool suggests the nearest one.
- `@pg.sql`, `@pg.sql_file` and `@pg.requires` stand alone. `@pg.schema` precedes `namespace`.

### 2.2 Items

| Annotation | On | Makes |
|---|---|---|
| `@pg.fn` | `pub fn` | SQL function or procedure |
| `@pg.operator` | a `@pg.fn` function | operator over it |
| `@pg.cast` | a one-argument `@pg.fn` function | cast |
| `@pg.trigger`, `@pg.event_trigger` | `pub fn` taking spec 05's trigger type | trigger function |
| `@pg.type` | struct | base type, with its I/O functions |
| `@pg.enum` | enum without payloads | `CREATE TYPE ... AS ENUM` |
| `@pg.composite` | struct | `CREATE TYPE ... AS (...)` |
| `@pg.domain` | refined type | `CREATE DOMAIN` |
| `@pg.ordered`, `@pg.hashed` | a `@pg.type` struct | comparison or hash functions, operators, operator class |
| `@pg.aggregate` | the state struct | aggregate and its support functions |
| `@pg.arg` | parameter | name, default, SQL type or `variadic` for one argument |
| `@pg.schema` | `namespace` | SQL schema for the items in it |
| `@pg.sql`, `@pg.sql_file` | nothing | custom SQL as a graph node |
| `@pg.only` | anything | version gate (00, section 6.3) |
| `@pg.test` | `pub fn` | in-server test (06) |
| `@pg.series` | a state struct with `next` | set-returning function, one value per call (03, section 10.4) |
| `@pg.opclass` | nothing | operator class for GiST, GIN, SP-GiST or BRIN over `@pg.fn` functions (03, section 9.4) |
| `@pg.label`, `@pg.other` | an enum variant | its SQL label; the variant that receives labels the code does not know |
| `@pg.state`, `@pg.session` | struct, or a function making one | no SQL; state that outlives a call (02, section 6.4) |
| `@pg.callbacks` | a state struct | a Postgres callback table: FDW, index or table access method, custom scan, output plugin (07, section 5.5) |
| `@pg.init`, `@pg.settings`, `@pg.guc`, `@pg.hook`, `@pg.worker` | see 05 | no SQL; the tool generates the C entry |

An annotated item must be `pub`: glue lives in another package, and Blood hides `priv` items from it even inside the same namespace (C3, RAN). The tool reports this itself, before Blood does.

### 2.3 `@pg.fn` options

| Option | Default | Notes |
|---|---|---|
| `name: "..."` | the Blood function's name | Over 63 bytes is an error; Postgres would truncate silently. |
| `schema: "..."` | from `@pg.schema`, else the extension's schema | |
| `immutable`, `stable`, `volatile` | `volatile` | `immutable` with `needs { pgood.Spi }` warns. It does not set SPI's mode (05, section 3). |
| `strict` | inferred | See below. |
| `parallel_safe`, `parallel_restricted`, `parallel_unsafe` | `parallel_unsafe` | Written out in SQL. |
| `leakproof`, `window`, `cost: N`, `rows: N` | off | `rows` only with a set result. |
| `security_definer` | off | Requires `search_path`. Without it, error. |
| `search_path: "..."` | none | Emitted as `SET search_path = ...`. |
| `support: path` | none | A planner support function. Adds a dependency. |
| `returns: "sql type"`, `returns_table: "a, b"` | from the result type | |
| `procedure` | off | `CREATE PROCEDURE`; result must be `()`. |
| `requires: [path]` | none | Extra ordering edges. |
| `symbol: "..."` | derived (section 5.3) | For a changed signature (section 11.3). |
| `sql: "..."`, `sql: false` | generated | Replaces or omits the statement. The C entry still exists. |
| `trust_domain` | off | Skips the check of a returned domain value (03, section 7.8). |
| `raw` | off | The author's function takes the `FunctionCallInfo` itself. Needs `pgsys.Raw`. |

**NULL.** If a function has SQL arguments and none is `Option<T>`, it is `STRICT`. Writing `strict` asserts this, and it is an error on a function with an `Option` argument. If some arguments are `Option<T>` and others are not, the function is not `STRICT`, and a NULL for a plain argument raises `22004` before Blood runs. pgrx infers `STRICT` the same way.

### 2.4 Blanking a multi-line annotation

Architecture rule 6.3.1 turns each annotation line into `//` plus spaces. A closing line that is only `)` is too short for `//`. If it is not indented, it becomes a blank line, and a `///` doc above it is then rejected as detached (C2, RAN). So:

> If an annotation contains a line shorter than two characters, the projector also changes each `///` of the doc comment above it to `//` plus one space. Lengths do not change. The docs above an annotation that stands alone, such as `@pg.sql`, always change, since Blood sees nothing there to document.

That compiles (C2, RAN). The cost is that Blood's own hover text loses the doc in that file. The item model keeps it for SQL comments, and `pgood lsp` can restore it. The template style closes on the last argument line, which avoids the case.

### 2.5 Codes of mistakes

A code never changes its meaning, so that tools and agents can rely on it. `PG01..` are from `tool/source`, the others from `tool/schema` and `tool/project`.

| Code | Mistake |
|---|---|
| PG0101 | a string, bracket or annotation that does not end or cannot be read |
| PG0102 | no such annotation, argument or value |
| PG0103 | an annotation where it cannot stand |
| PG0104 | an `@pg.only` that is wrong, or leaves code in no version |
| PG0105 | the item cannot be what its annotation says: not `pub`, generic, wrong signature |
| PG0106 | options or annotations that exclude each other or need another |
| PG0107 | something that PGOOD understands but cannot build yet |
| PG0108 | layers for callbacks: not `pub`, two for one hook, or a table without a function that Postgres calls unasked (07, section 5.4) |
| PG0201 | a type that SQL does not have |
| PG0301 to PG0313 | SQL objects that cannot be created (section 8) |
| PG0314, PG0315 | custom SQL: a wrong `creates`, or a wrong gate in a file |
| PG0316 | a file that `@pg.sql_file` names is not there |


## 3. The item model

The collector reads the author's source once. It reads item headers, not bodies: parameter lists, result types, `fails`, field and variant lists. It is part of `tool/source` (06, section 4.4), in [`model.blood`](../../tool/source/src/model.blood). An item or member is in the model if it carries an annotation. An annotated item must be `pub`.

```blood
pub struct Span  { pub file: str, pub line: u64, pub col: u64, pub len: u64 }      // columns and lengths in characters, as Blood counts
pub struct Gate  { pub min: u64, pub max: u64 }                     // inclusive majors, intersected with every enclosing gate
pub struct TypeText { pub text: str, pub span: Span }               // as written, `view` and `mut` removed
pub struct Param { pub name: str, pub ty: TypeText, pub mode: Mode, pub notes: Vec<Note>, pub span: Span }
pub struct Item  {
    pub path: str              // geo.distance
    pub namespace_: str        // geo: where its type texts must be resolved
    pub kind: ItemKind         // Function, Struct, Enum, Refined, Service, Namespace, or Alone for @pg.sql and its like
    pub doc: str
    pub gate: Gate
    pub notes: Vec<Note>       // parsed annotations
    pub span: Span
}
```

The model covers **all majors at once**. A view for major `V` keeps the items whose gate contains `V`. Section 10 needs the whole model, to find two items that claim one SQL identity on the same major.

**Checking the collector.** `blood map --sig --json <package>` prints the signature of every public item as text, with modes and `fails` (C3, RAN). Type names are as written, not resolved, so the comparison is between texts. `pgood check` compares these with the collector's view of each annotated function. A mismatch is a PGOOD bug and stops the build. If Blood's syntax outgrows the collector, this output is also the fallback source of signatures.

**Result context.** A first parameter of type `pgood.Context` is not an SQL argument (00, section 1.2), nor is a `mut out: pgood.Rows<...>` sink or a parameter type that spec 05 lists as supplied by the server. These few types are matched by full path. That is safe because Blood has no plain type aliases (00, section 2.1).

## 4. Resolving types without running the extension

### 4.1 The trait

```blood
/// Who creates the SQL type.
@derive(std.Json, Eq) pub enum Origin { Builtin, Extension { name: str }, Owned { ident: str } }
/// How a value crosses the glue boundary. The set belongs to spec 03.
@derive(std.Json, Copy, Eq) pub enum Pass { Bits, Pod, Fixed, Str, Bytes, Slice, Handle, Decode, Label, Row }
@derive(std.Json, Copy, Eq) pub enum Dir { Both, ArgOnly, ReturnOnly }

@derive(std.Json) pub struct SqlShape {
    pub sql: str
    pub origin: Origin
    pub pass: Pass
    pub dir: Dir = Dir.Both
    pub dims: u32 = 0
    pub nullable: bool = false
    pub elem_nullable: bool = false
}
pub trait SqlType { fn shape() -> SqlShape }

impl SqlType for i32 { fn shape() -> SqlShape { SqlShape.builtin("int4", .Bits) } }
impl<T: SqlType> SqlType for Option<T> {
    fn shape() -> SqlShape { SqlShape { nullable: true, ..SqlType.shape<T>() } }
}
impl<T: SqlType> SqlType for Vec<T> {
    fn shape() -> SqlShape {
        let s = SqlType.shape<T>()
        s.dims += 1
        s.elem_nullable = s.nullable
        s.nullable = false
        s
    }
}
```

This compiled and ran (C4). Identity (`Origin.Owned.ident`) and spelling (`sql`) are separate, which is the lesson of pgrx 0.18's `TYPE_IDENT`. Wrappers keep the inner identity and change only the shape.

- `pgood` implements `SqlType` for built-in types (03 owns the list).
- For author types the tool generates the impl. An author may write it by hand to map a type to one that exists already:

```blood
impl pgood.SqlType for Geometry {
    fn shape() -> pgood.SqlShape { pgood.SqlShape.external("postgis", "geometry", .Handle) }
}
```

### 4.2 Where generated impls go

Blood rejects an impl outside the package of its trait or its type: `orphan_impl`, even when the file opens the type's namespace (C3, RAN). Glue therefore cannot implement `SqlType` for `geo.Point`. The tool adds one file to the **projected copy** of the author's package:

```blood
// @generated by pgood 0.1.0 from src/geo.blood; do not edit
namespace geo
impl pgood.SqlType for Point { fn shape() -> pgood.SqlShape { pgood.SqlShape.owned("geo.Point", .Pod) } }
```

It is named `<ext>__pgood.blood`, needs no `ffi`, and never appears in the author's tree.

### 4.3 Slots

A **slot** is one place where a type matters to SQL: an argument, a result, a table column, an aggregate state, a composite field. The tool numbers them and writes a program:

```blood
// @generated by pgood 0.1.0; do not edit
namespace geo_schema
pub fn main() needs { std.sys.Stdio } fails { std.sys.IoError } {
    let out = ""
    geo.pgood_slot_0(mut out)
    geo.pgood_slot_1(mut out)
    geo.pgood_slot_2(mut out)
    std.sys.Stdio.write_out(out)?
}
namespace geo
pub fn pgood_slot_0(mut out: str) { pgood.slot<Point>(mut out, 0) }
pub fn pgood_slot_1(mut out: str) { pgood.slot<f64>(mut out, 1) }
pub fn pgood_slot_2(mut out: str) { pgood.slot<Option<Point>>(mut out, 2) }
```

`pgood.slot<T: SqlType>` appends one JSON line:

```json
{"id":0,"shape":{"sql":"","origin":{"Owned":{"ident":"geo.Point"}},"pass":"Pod","dir":"Both","dims":0,"nullable":false,"elem_nullable":false},"size":16,"align":8}
```

Both blocks are the form that ran (C4). **Each slot is its own function**, because Blood reports only the first missing impl in a function, even with `--all-errors` (C3, RAN); with one function for all slots, an author would see one type error per run. Three properties matter:

1. **Names resolve as the author wrote them.** A file in another package may open `namespace geo`, and a bare `Point` then means `geo.Point` (C3, RAN). One section is generated per author namespace. This also handles sub-namespaces, where a bare parent name is *not* in scope.
2. **Size and alignment come from the compiler**, so `INTERNALLENGTH` and `ALIGNMENT` cannot disagree with the struct. They are the size and alignment of the Blood type as spelled: 24 bytes for `Option<Point>`, where `Point` has 16. A type's definition therefore uses a slot for the bare type.
3. **Nothing from Postgres is linked.** `SqlType` is pure, so no layer and no `extern service` is reached, and the program links as an ordinary executable. This held with an author package that declares `ffi` and contains raw code (C5, RAN).

The program is its own package, `<ext>_schema`, with `caps: [.Stdio]`, because the author's `caps: []` must not be widened. It is a second workspace root beside glue. Both roots checked and built in one workspace (C5, RAN).

Row types such as `Rows<(i64, Point)>` expand lexically into one slot per tuple element. A named struct used as a row must be a `@pg.composite`.

**Cost** on a laptop, for a tiny extension: 1.2 to 2.5 s with an empty store, 0.02 to 0.04 s when nothing changed. The tool always runs it and lets Blood's store decide what is stale.

### 4.4 Errors in types

Each slot is on its own line, and the tool writes `slots.map.json` from generated line to author span. The line is what identifies the slot: Blood's column is that of the call, not of the type. A missing impl looks like this (C3, RAN):

```text
[check] rejected trait_impl: no impl of `pgood.SqlType` for `geo.Point2` (geo.pgood_slot_9) at schema/src/main.blood:25:37 (expr 0)
```

The tool rewrites it at the author's parameter:

```text
error[PG0201]: `Point2` has no SQL type
  --> src/geo.blood:31:18
   |
31 | pub fn area(shape: view Point2) -> f64 {
   |                         ^^^^^^ parameter `shape` of geo.area
   = help: add @pg.type to `Point2`, or write `impl pgood.SqlType for geo.Point2`
```

`blood check --json` puts each diagnostic in a string, not in fields, so the tool parses `[stage] rejected code: ... at file:line:col`. Name errors come from the `load` stage and hide later stages, even with `--all-errors` (C3, RAN), so the tool runs `blood check` on the author's package first, then the slots, then glue. Any error located in *glue* is reported as an internal PGOOD error with the generated file attached, since the slot pass should have caught every author mistake.

A shape with `dir: ArgOnly` in a result slot, or the reverse, is reported the same way.

### 4.5 Why not read the compiled library?

pgrx 0.18 replaced a two-build pipeline with metadata in a section of the shared library. This design has a helper program again, so the difference needs stating.

| | pgrx before 0.18 | pgrx 0.18 and later | PGOOD |
|---|---|---|---|
| Where metadata comes from | A helper binary linked with the extension | A section in the library | A program that links only type descriptions |
| Extension compiled | twice, with different configuration | once | once |
| Needs stand-ins for Postgres symbols | yes | no | no; none is reachable |
| Can disagree with the library | yes | no | Only through a tool bug: both come from one item model in one run |
| Works when the target is another platform | awkward | needs an object-file reader | The program runs on the host. Layouts agree on all our targets (C10: RAN on macOS arm64, ASSUMED elsewhere) |

Two facts favor the program. No attribute was found that places Blood data in a named section (a search of `compiler/resolve` and `compiler/syntax`; not proof), and glue generation needs the answers *before* the library exists (G5).

What we give up is recovering SQL from a bare library. The released snapshot (section 11) covers that need.

## 5. Glue and entry points

### 5.1 Arguments go by value

The entry point is the template of [02, section 2.1](02-runtime-safety.md). It passes each argument by value, `int4` as `int32` and so on, and a type held by reference as its `Datum`. A body that needs NULLs or the call context takes `fcinfo` instead. A failure has no return code: glue leaves the error with `pgood.hand_over` (02, section 3.2).

**Alternative: one C signature for every body**, with pointers to the arguments and the result. An earlier version had it, and its C needed no types. Rejected: a body that takes or uses a pointer pays for Blood's whole export boundary, about 13 ns per call (02, section 11). The C still knows only the argument's pass-by-value type, which comes from the resolved slot.

### 5.2 Glue

Architecture section 6.4 has glue call `pgood.FromDatum` on the spelled type. **That cannot work for any type held by reference.** Blood traits are pure: a trait method that declares `needs` is `old_syntax`, "traits are strictly pure" (C6, RAN; `compiler/resolve/items.blood`). Reading memory needs `std.Unsafe`.

So glue calls plain generic functions that may declare `needs`, and the resolved `pass` picks which. This is why slots are resolved first.

| `pass` | Argument | Result | Bound |
|---|---|---|---|
| `Bits` | the C value itself | the C value itself | a type C has; otherwise `pgood.Bits`, a pure trait |
| `Pod` | `pgood.pod<T>(datum)` | `pgood.ret_pod(v)?` | `T: Copy`; uses `Ptr.read`, which requires it |

03, section 3.2 owns the full set and the helpers; these two show the form. The table lives in `pgood` as data the tool reads, so adding a `pass` does not change the generator.

```blood
// @generated by pgood 0.1.0 from src/geo.blood; do not edit
namespace geo
// src/geo.blood:14 geo.distance
@export("geo_body_distance") pub fn pgood_x_distance(a0: u64, a1: u64) -> f64 {
    provide { std.Unsafe } { distance(pgood.pod<Point>(a0), pgood.pod<Point>(a1)) } }
```

This form ran on all five majors, dev and release (C8). Rules:

- `@export` works in a section that opens the author's namespace. The *package* is still glue, so architecture rule 2.1.2 holds.
- Generated names start with `pgood_`. The tool rejects author items with that prefix.
- **NULL.** A function whose arguments are all required is `STRICT`, so Postgres skips the call and nothing is tested. Otherwise the body reads `fcinfo`: an optional argument becomes `.None`, and a NULL for a required one fails with `22004`.
- A body that can fail ends in one `catch` that calls `hand_over`. One that calls nothing of Postgres's needs neither.
- `provide` lists every service that is legal at this kind of entry, from the table that 07 section 5.7 generates, so adding a call to the author's function never changes glue. Blood compiles only what is reached. A function with no `needs` gets only what its conversions use.
- `Ffi.symbols` in the glue package lists every exported body. Blood refuses an `@export` name that is missing there (01, RAN).
- Each type in `fails` gets a `catch` arm calling `pgood.ToError` (02).
- A comment gives the author's file and line, for backtraces and review.

The tool compares `blood build --emit-header` output with the expected prototype for every body.

### 5.3 C

```c
/* @generated by pgood 0.1.0 from src/; do not edit */
#include "pgood.h"

#ifdef PG_MODULE_MAGIC_EXT                      /* 18 and later */
PG_MODULE_MAGIC_EXT(.name = "geo", .version = "1.0");
#else
PG_MODULE_MAGIC;
#endif

extern double geo_body_distance(uint64, uint64);
PG_FUNCTION_INFO_V1(geo_distance);
Datum geo_distance(PG_FUNCTION_ARGS) { ... }    /* the template of 02, section 2.1 */
```

There is one such block per function, and nothing else per function. **The entry point does not compare the number of arguments with the declaration.** SQL that is older than the library is a release-time matter: the tool refuses to change what a released symbol takes (11.3). A person who writes `CREATE FUNCTION` by hand with the wrong arguments gets what C gives.

**Symbols.** `<ext>_<function>`. For a function in a sub-namespace, dots become underscores: `geo.admin.reset` is `geo_admin_reset`. Two items with one symbol are an error that suggests `symbol:`. SQL overloads are separate Blood functions sharing a `name:`.

**Magic block.** One per library, in C. The version string is the extension version, so `pg_get_loaded_modules()` reports it on 18 and later.

**`_PG_init`** is generated only when an item needs it (05). It has the standard entry point.

**Exports.** `Pg_magic_func`, `_PG_init` if present, and `X` and `pg_finfo_X` for every function and tombstone. In C8 the library exported exactly these.

## 6. Tombstones

Postgres looks up a C function's symbol when the function is **created**, not only when it is called. `fmgr_c_validator` in `src/backend/catalog/pg_proc.c` always does so, whatever `check_function_bodies` says, and its comment gives the reason: loading dumps. Two ordinary situations then break if a symbol disappears. Both ran on all five majors (C9):

| Situation | Without the symbol | With a tombstone |
|---|---|---|
| Upgrade chain 1.0 to 1.1 to 1.2, where the 1.1 script creates a function that 1.2 removes | `ALTER EXTENSION UPDATE` fails with `could not find function "geo_old_area" in file ...`, and the database stays at 1.0 | completes |
| New library installed, `ALTER EXTENSION UPDATE` not yet run | A call fails with that same internal message | The call says that the function was removed |

So for major `V`:

```text
tombstones(V) = symbols that a supported released snapshot has for V
              - symbols with a body in V
```

A tombstone raises `0A000` and says why: `function "geo_old_area" is not available: it was removed in geo 1.0`. It is an ordinary entry point whose Blood body fails.

`supported_from = "1.0"` in `pgood.toml` drops older snapshots, and with them their tombstones. The tool then also refuses to ship upgrade scripts that start below it.

pgrx has no equivalent that we found.

**Not covered: `pg_upgrade`.** It is out of scope (REQUIREMENTS.md). A function gated to old majors has the same missing-symbol problem there, and the same mechanism would solve it by adding the symbols of every major to the set. One scratch run from 16.15 to 17.11 failed without a tombstone and completed with one; it is not kept as a probe.

## 7. What each annotation generates

SQL names are quoted only when Postgres requires it. Every statement is preceded by `-- src/geo.blood:14 geo.distance`.

### 7.1 Base types

`@pg.type(name:, align:, storage:, category:, preferred:, delimiter:, like:, binary, typmod_in:, typmod_out:, analyze:, subscript:)`

The author implements `pgood.InOut` (03). `binary` adds `RECEIVE` and `SEND`. The tool generates bodies `<type>_in`, `<type>_out`, `<type>_recv`, `<type>_send`, and this SQL order: shell, support functions, full definition. For a `Pod` type, `INTERNALLENGTH` is the slot's size, `ALIGNMENT` its alignment and `STORAGE = plain`. A written `align:` that disagrees with the compiler is an error. Alignment 16 is rejected: Postgres has nothing above `double`. For other types `INTERNALLENGTH = variable` and `STORAGE = extended` unless given.

I/O functions are `IMMUTABLE STRICT PARALLEL SAFE`. The author can override this, for example for input that depends on a setting.

**Changing a stored type's shape is the author's responsibility.** PGOOD warns when a release changes the layout of a type (11.2) and does nothing more.

A `Pod` struct with padding is an error, because Postgres compares and hashes raw bytes in places and padding is not stable. `@repr(C, nopad)` satisfies it.

### 7.2 Operators and casts

```blood
@pg.fn(name: "geo_distance", immutable, parallel_safe)
@pg.operator(name: "<->", commutator: "<->")
pub fn distance(a: view Point, b: view Point) -> f64 { ... }
```

Options: `commutator`, `negator`, `restrict`, `join` (strings, SQL names), `hashes`, `merges`. A binary operator has two arguments, a prefix operator one. Names are checked against Postgres's lexical rules. A `commutator` or `negator` that no extension operator defines is an error unless written `"schema.op"`: Postgres accepts it and leaves a shell operator (C15, RAN).

`@pg.cast(implicit)`, `(assignment)` or `(explicit)`. The source and target come from the slots. `@pg.cast(inout, from: T, to: U)` and `(binary, ...)` need no function.

### 7.3 Ordering and hashing

`@pg.ordered` generates `<type>_cmp`, six comparison functions, six operators with standard selectivity functions, and a default btree family and class. **All seven come from one function**, so they cannot disagree:

```blood
/// Values `std.Ord` calls unordered sort last and equal each other.
pub fn sql_cmp<T: Ord>(a: T, b: T) -> i32 {
    let ua = std.Ord.unordered(a)
    let ub = std.Ord.unordered(b)
    if ua || ub { return if ua && ub { 0 } else if ua { 1 } else { -1 } }
    match std.Ord.cmp(a, b) { .Less => -1, .Equal => 0, .Greater => 1 }
}
```

RAN for `f64` NaN (C4). This matches how Postgres orders `float8`. SQL `=` is `sql_cmp == 0`, not `std.Eq`, which says NaN differs from itself and would corrupt an index.

`@pg.hashed` generates `FUNCTION 1` and `FUNCTION 2` (seeded) and a hash operator class, and adds `HASHES` to `=`. It requires `pgood.StableHash`, **not** `std.Hash`: results are stored in hash indexes and decide partition placement, so they must never change with a Blood release. 03 must define `StableHash` with a fixed algorithm, and equal values under `sql_cmp` must hash equally.

### 7.4 Aggregates

Marked on the state struct. The functions are ordinary Blood functions, so they can be tested without a server.

```blood
@pg.aggregate(name: "geo_centroid", step: centroid_step, finish: centroid_finish, combine: centroid_combine, parallel_safe)
@repr(C) @derive(Copy)
pub struct Centroid { pub n: i64, pub sx: f64, pub sy: f64 }

pub fn centroid_step(mut s: Centroid, p: view Point) { ... }
pub fn centroid_combine(mut s: Centroid, other: view Centroid) { ... }
pub fn centroid_finish(s: view Centroid) -> Option<Point> { ... }
```

- Aggregate arguments are `step`'s parameters after the state. The result is `finish`'s result, or the state type if there is no `finish`.
- By default the SQL state is `internal`: one block in the aggregate's memory context, zeroed on first use. Zero must be a valid start; otherwise give `init: path`. Step and final glue refuse calls from outside an aggregate through `AggCheckCallContext`.
- A `Copy` `@repr(C)` state is one flat block. Any other struct is parked: `Held<T>` keeps it in the aggregate's context and drops it with the group (02, section 6.4; 03, section 11).
- `state: "sql"` uses the struct's own SQL type. It then needs `@pg.type`.
- `combine` with an `internal` state requires `bind.Pack` on the struct. The tool generates `SERIALFUNC` and `DESERIALFUNC` from it. The bytes start with the library's build id, because a parallel worker can load a newer file than its leader (V7); a mismatch is an error.
- `space: N` sets `SSPACE` for a state whose real size is on Blood's heap.
- Moving aggregates: `inverse:` and `moving_finish:`. Ordered-set and hypothetical: `direct: N`, `hypothetical`. Also `sort_operator:`, `final_modify:`, `final_extra`. `SSPACE` is the slot size.

Glue for step reads the block, calls the function and writes it back. That form ran for step, finish, NULL input and an empty group (C8). `combine` and serialization were not run (C11).

### 7.5 Enums, composites, domains, triggers

- **`@pg.enum`**: labels are variant names in snake case, or `@pg.label("...")` on the variant. Order is declaration order. The value-to-OID mapping at run time is 03's.
- **`@pg.composite`**: one slot per field. pgrx leaves this to hand-written SQL; here the struct is the definition.
- **`@pg.domain(check: "...")`**: `type Percent = u64 where self <= 100` becomes a domain over the base type. The SQL check is written by hand, because translating the Blood rule could change its meaning. `not_null` is available. Blood traps when a refined value breaks its rule, so glue calls `T.check(n)` and raises `23514`.
- **`@pg.trigger`**: `RETURNS trigger`, no SQL arguments. The tool does not create triggers on tables; authors do that in `@pg.sql`.

## 8. The SQL graph

**Exists** in `tool/schema`: `script(extension, entities)` gives the install script, or every mistake with its place. It takes plain values ([`entity.blood`](../../tool/schema/src/entity.blood)); nothing makes them from annotations yet, because that needs the slots of 4.3. Written differently from this section's first draft:

- A script has headed parts: schemas, types, functions, operators and casts, ordering and hashing, aggregates, the author's SQL. Within a part, statements sort by schema and name, and the functions of a type or an aggregate stay with it. A part repeats where a dependency requires it.
- `requires: [Point]` means everything that the item makes. A table with an index on `Point` then comes after the operator class.
- `creates: [type: Shape, name: "shape"]` gives the SQL name as well, because nothing else knows it.
- A comment in SQL comes from the item's doc, once: on the function rather than on its operator. `\do` in psql shows the function's comment for an operator without one.
- Postgres replaces `MODULE_PATHNAME` and `@extschema@` and drops lines that start with `\echo` before it parses a script, inside strings as well. Names and strings that contain these are written with escapes, so a doc comment or a label cannot be changed by it.
- Postgres makes an operator family with its class, so no family is written.
- Scripts for the example of section 14 and for one with every kind of object installed on 15.19, 16.15, 17.11, 18.6 and 19rc1 against stub libraries. `amvalidate` accepted the classes, and `DROP EXTENSION` left nothing (RAN by hand; `pgood test` cannot install an extension yet).

**Names of built-in types.** An unqualified name finds `pg_catalog` first, so a type that an author calls `point` would be created, and every use of it would mean the built-in type. `script` refuses such a name (`PG0313`) on the majors that have the type, unless the item is in an `@pg.schema`, where names are always qualified. The names come from `share/postgres.bki` of each configured install (`add_builtins`): 257 on 15 to 19, row types of the system catalogs included.

**Spellings of one type.** `int`, `INTEGER` and `int4` are one type. Two functions, operators or casts are compared after folding what only Postgres's grammar knows, without `(n)` (`folded`). The script keeps the author's spelling.

### 8.1 Nodes and edges

```text
Schema  TypeShell  TypeDef  Enum  Composite  Domain  Function  Operator  Cast
OpFamily  OpClass  Aggregate  Custom
```

pgrx keeps a type and its I/O functions in a cycle and finds strongly connected components (`tarjan_scc` in `pgrx-sql-entity-graph/src/graph.rs`), then orders inside a component by explicit `requires`. Splitting the type removes the cycle. With the type as one node, the example's graph has a cycle; split, it orders and installs on every major (C8, C15, RAN):

| Node | Depends on |
|---|---|
| any node in a schema | that `Schema` |
| `TypeDef(T)` | `TypeShell(T)`, and T's support functions |
| a support function of T | `TypeShell(T)`, and `TypeDef` of every other type it uses |
| any other `Function` | `TypeDef` of every owned type it uses, and its `support:` function |
| `Operator`, `Cast` | its function |
| `OpClass` | its family, operators, support functions, `TypeDef` |
| `Aggregate` | its functions, `TypeDef` of its types |
| `Custom` | its `requires`; everything, if `position: "last"`; nothing depends on more than its `creates` |
| anything | nodes in its `requires`; the `Custom` that `creates` a type it uses |

`position: "first"` makes every other node except schemas depend on the block. At most one block may use each position.

### 8.2 Order

Kahn's algorithm with a priority queue ordered by (node kind, schema, SQL name, argument types). The result depends only on the set of nodes, not on file order, so moving a function between files changes nothing but comments. Work is O((n + e) log n). Ten shuffles of the example's nodes gave the same script (C15, RAN). Sorting by kind alone does not work: a type definition would come before its I/O functions.

A cycle is an error that prints the path with author positions:

```text
error[PG0310]: these SQL objects need each other
   geo_views (src/geo.blood:80) requires geo.places
   geo.places (src/geo.blood:52) requires geo_views
```

### 8.3 Checks before any SQL is written

1. Every `Owned` identity in a slot has exactly one producer: a type item or a `creates` entry. None, or two, is an error.
2. Every `Extension { name }` appears in `requires` in `pgood.toml`.
3. No two nodes have the same SQL identity, where a function's identity includes its argument types.
4. A `default:` follows no argument without one. `variadic` is last and an array.
5. At most 100 arguments. Results agree with `returns_table`.

### 8.4 Custom SQL

```blood
@pg.sql(name: "geo_places_table", requires: [Point], creates: [table: "geo_places"], """
    CREATE TABLE geo_places (id int8 GENERATED ALWAYS AS IDENTITY, at geo_point NOT NULL);
    SELECT pg_catalog.pg_extension_config_dump('geo_places', '');
    """)

@pg.sql_file("sql/views.sql", name: "geo_views", requires: [geo_places_table, places])
```

`creates` accepts `type: Path`, `enum: Path`, `function: Path` and `table: "name"`. A `type:` makes the block the producer for a Blood type with a hand-written definition. Files under `sql/` gate regions with `-- @pg.only(min: 17)` and `-- @pg.end`, blanked by the same rules.

The tool does not parse custom SQL beyond quotes, comments and statement ends. It checks that the text ends in a complete statement, so one block cannot swallow the next.

### 8.5 Schemas and `search_path`

- `@pg.schema("geo_admin")` before `namespace geo.admin` places its items in that SQL schema. The tool emits `CREATE SCHEMA` unless `external: true`.
- Items in the extension's own schema are written **unqualified**. `CREATE EXTENSION` puts the target schema first in `search_path`. Items in other schemas are always qualified, both where created and where used.
- Types from a required extension are `@extschema:name@.type` on 16 and later. Version 15 does not substitute that token (C15, RAN; `execute_extension_script` in `src/backend/commands/extension.c`), so there the name is unqualified and relies on `search_path`, which includes required extensions' schemas.
- `@extschema@` is replaced only when the extension is not relocatable (same function). Using it with `relocatable = true` is an error, as is `@pg.schema` with `relocatable = true`: such an extension installs, but Postgres then refuses `SET SCHEMA` (C15, RAN).
- For `security_definer`, the suggested value is `search_path: "@extschema@, pg_temp"`.

## 9. Control file and libraries

`pgood.toml` holds the metadata (06 owns the file; these keys are required):

```toml
[extension]
version        = "1.0"
comment        = "Points and distances"
relocatable    = true
superuser      = true
trusted        = false
schema         = ""            # omit for the user's choice
requires       = []
supported_from = "1.0"
versioned_library = false
```

The generated `geo.control` for each major contains `default_version`, `comment`, `relocatable`, `superuser`, and the rest only when set. `no_relocate` is written on 16 and later only: 15 rejects a control file with a parameter it does not know (C15, RAN). The tool checks what Postgres checks at `CREATE EXTENSION`: no `--` in names or versions and no leading or trailing `-`. Like pgrx, it also rejects `trusted` without `superuser`, where it means nothing.

`module_pathname = '$libdir/geo'`. Hard-coding `$libdir/` is compatible with `dynamic_library_path` on 18, which strips the prefix for simple names (`load_external_function` in `src/backend/utils/fmgr/dfmgr.c`).

The script begins with:

```sql
\echo Use "CREATE EXTENSION geo" to load this file. \quit
```

### Versioned libraries

`versioned_library = true` installs `geo-1.1.so`, omits `module_pathname` and writes `'$libdir/geo-1.1'` in SQL. Old and new versions can then coexist on disk.

The catch: `ALTER EXTENSION UPDATE` does not touch functions the script does not mention, and they keep pointing at the old library. The tool therefore appends `CREATE OR REPLACE FUNCTION` for **every** C function to each upgrade script in this mode. That ran on 15 to 19 with a view depending on one of the functions: the view survived, and only `geo-1.1` remained in `pg_proc.probin` (C7). Tombstones are still needed for chains.

**What it cannot be combined with.** Two versions in one backend each run `_PG_init`. The second fails when it defines a setting the first already has (V6, RAN), would install every hook twice and would ask for the same shared memory with another layout. `pgood check` therefore refuses `versioned_library = true` in an extension that has settings, hooks, declared shared memory, workers, a WAL resource manager or `shared_preload_libraries` in its documentation keys. Splitting those into a small unversioned library is possible by hand and is not planned.

Default: one unversioned library. Versioned ones suit servers that hold many databases at different extension versions, for extensions that are only functions and types.

The library file suffix differs on macOS: 15 looks for `.so`, 16 and later for `.dylib` (C8, RAN). 06 must name the file by asking the installation.

## 10. Several majors

Each major gets its own slots, glue, C, SQL and control file, in `.pgood/pg<V>/`. Three cases:

| Gate | Effect |
|---|---|
| Inside a body, or on a private item | None on SQL. The usual choice. |
| On an annotated item | That object exists only on those majors. |
| Two items, disjoint gates, same SQL identity | One object, two implementations. |

Overlapping gates on one identity are an error, found from the whole model without building every major.

`pgood schema --all` prints where the surfaces of the majors differ. A gate inside a body keeps the same SQL everywhere, which is easier on users, and the body can raise `0A000` where a feature is missing. `pg_upgrade` does not add or drop gated objects when a database changes major; that is out of scope.

## 11. Releases and upgrades

pgrx generates install SQL but, as its own guide says, not upgrade scripts, because it does not know what the last release looked like (`docs/src/upgrades.md`). The missing input is a record of each release, so PGOOD commits one.

### 11.1 Snapshots

`pgood release` writes `sql/released/1.0.json`: one entry per graph node, merged across majors.

```json
{ "id": "function geo_distance(geo_point, geo_point)", "kind": "function", "majors": [15, 16, 17, 18, 19],
  "symbol": "geo_distance", "slots": ["geo_point", "geo_point", "float8"],
  "props": { "volatility": "immutable", "strict": true, "parallel": "safe", "cost": null },
  "requires": ["type geo_point"],
  "sql": "CREATE FUNCTION geo_distance(a geo_point, b geo_point) RETURNS float8 ..." }
```

It stores the rendered SQL, so a later tool version can rebuild `geo--1.0.sql` exactly. Snapshots are append-only. `pgood check` verifies them against a hash recorded in the file and refuses edits.

### 11.2 Differences

**Order of work.** `verify` (11.5) and the errors in this table come first: they catch what corrupts data. Until drafting exists, the author writes the upgrade script by hand from the printed difference, and `verify` proves it.

`pgood schema diff [--from 1.0]` compares the last snapshot with the source. `--write` drafts `sql/geo--1.0--1.1.sql`.

| Change | Drafted SQL | Needs review |
|---|---|---|
| Object added | its `CREATE`, in graph order | no |
| Object removed | `DROP`, in reverse order, never `CASCADE` | yes |
| Function options, argument defaults added | `CREATE OR REPLACE FUNCTION` | no |
| Argument names, result type | `DROP` then `CREATE` | yes: dependent views block it |
| Argument types | the old identity removed, the new one added | yes |
| Enum label added | `ALTER TYPE ... ADD VALUE ... BEFORE/AFTER` | no; the same script may not use the new value |
| Enum label removed or reordered | nothing; error | must be solved by hand |
| Composite field added, removed or retyped | `ALTER TYPE ... ATTRIBUTE` | yes: stored rows |
| Base type size or alignment | nothing; error | stored data would be misread |
| Base type storage, support functions | `ALTER TYPE ... SET (...)` where Postgres allows it, else error | yes |
| Operator options | `ALTER OPERATOR` where the major allows it, else drop and create | yes |
| Operator class or family | `ALTER OPERATOR FAMILY` for additions, else drop and create | yes: indexes |
| Aggregate | `CREATE OR REPLACE AGGREGATE`, or drop and create | depends |
| Custom SQL text | nothing; `-- pgood:todo` with both texts in comments | yes |

Lines that need review carry `-- pgood:review <reason>`. `pgood package` refuses a script that still contains `pgood:review` or `pgood:todo`. Removing the marker is the approval. A diff cannot detect a rename; `renamed_from: "old"` on the item turns a drop and create into `ALTER ... RENAME`.

Changing a base type's *layout* without its size cannot be seen in SQL, so the snapshot also stores the struct's field names, types and offsets, and a change is a warning. Values already stored are the author's responsibility.

### 11.3 A symbol keeps its meaning

If a function keeps its symbol but its arguments or result change, then between installing the library and running `ALTER EXTENSION UPDATE`, old SQL calls new code with the wrong arguments. Nothing detects that at run time. The diff against the released snapshot reports it as an error, in every build and not only at release, and suggests `symbol: "geo_distance_v2"`; the old symbol becomes a tombstone. Alternatively the author keeps the old function with `sql: false`, and existing calls keep working.

### 11.4 Changes in parallel

Data migrations and hand-written steps go in `sql/unreleased/<id>.<slug>.sql`, one file per change, as in pgrx's fragments. A header places each one:

```sql
-- pgood: after geo_places_table
-- pgood: depends-on 102
ALTER TABLE geo_places ADD COLUMN note text;
```

`before <node>` and `after <node>` make a fragment a node in the upgrade graph, so its order against generated statements is checked. `pgood release` merges fragments into the script and removes them. Since additions are drafted from the diff, fragments hold only what cannot be derived.

### 11.5 Proving an upgrade

`pgood schema verify`, for each major and each supported starting version:

1. Start a scratch server with the **new** library only. Tombstones make every old install script loadable, so no old checkout is needed.
2. Database A: `CREATE EXTENSION geo VERSION '1.0'` from the snapshot, then `ALTER EXTENSION geo UPDATE`.
3. Database B: `CREATE EXTENSION geo`.
4. Compare the extension's members through `pg_depend`: `pg_describe_object`, plus the columns that matter from `pg_proc`, `pg_type`, `pg_operator`, `pg_opclass`, `pg_amop`, `pg_amproc`, `pg_aggregate`, `pg_cast`, `pg_enum`, `pg_attribute` and `pg_constraint`, with OIDs replaced by names.

A prototype covering `pg_proc` and `pg_type` ran on 15 to 19 (C7): all members were identical after an upgrade. Removing `PARALLEL SAFE` from one upgraded function was reported, and so was a missing function. The check must also fail when it finds **no** members, or when its own query fails: two versions of the probe compared two equal lists that held nothing or an error message, and reported success. Compare only within one major: from 17 on, an extension's array types are listed as members too.

This verifies the schema, not migrated data. Authors test data with `@pg.test(upgrade_from: "1.0")` (06).

## 12. Tests

`@pg.test` functions need C entries, so a test build has its own glue and library. Their SQL goes in a separate `geo_tests.sql`, which the harness runs after `CREATE EXTENSION`. It creates functions in schema `pgood_tests`, outside the extension.

The script under test is then byte for byte the script that ships. In pgrx, test functions are extension members during tests.

## 13. Commands and files

| Command | Does |
|---|---|
| `pgood schema [--pg V] [-o FILE]` | Print the install script |
| `pgood schema ITEM...` | Only these items and what they need, with `ALTER EXTENSION ... ADD`, to paste into a live database |
| `pgood schema --dot` | The graph, for Graphviz |
| `pgood schema --all` | Compare majors (section 10) |
| `pgood schema diff`, `pgood schema verify` | Sections 11.2 and 11.5 |
| `pgood expand [--pg V] ITEM` | Projected source, glue, C and SQL of one item |
| `pgood release` | Snapshot, merge fragments, final upgrade script |

```text
.pgood/pg17/
  ws/workspace.blood
  ws/geo/...              projected source, plus geo__pgood.blood
  ws/geo_glue/src/glue.blood
  ws/geo_schema/src/main.blood
  ws/{pgood,pgsys}/
  c/entries.c  c/exports.{txt,map}
  out/items.json  out/slots.map.json  out/slots.jsonl
  out/geo.control  out/geo--1.0.sql  out/geo_tests.sql
```

**Order within one major**: project, collect, write sidecar and slots, check the author's package, run slots, build the graph, write glue and C, build, link. SQL is ready before the library is compiled, so `pgood schema` never builds one.

**Caching.** Every generated file is a pure function of the item model, slot results, configuration and tool version, and is rewritten only when its bytes change. Editing a function body changes no generated file.

**Where the code lives.** `tool/schema/`: `annot` (grammar), `collect`, `resolve`, `graph`, `render`, `snapshot`, `diff`, `verify`. All in Blood. `pkg/graph` has a topological sort (`DiGraph.toposort`) but no control over ties, so the ordering in 8.2 is ours. JSON uses `std.Json`.

## 14. End to end

The sources and outputs below match what ran on 15, 16, 17, 18 and 19, in dev and release builds (C8). The glue was written by hand, and the C was generated from it (02, section 2.1). The author's file went through a small projector with the rules of 00, section 6.3.

### 14.1 Author

```blood
/// Points.
namespace geo

@pg.type(name: "geo_point", align: "double")
@pg.ordered
@repr(C) @derive(Copy)
pub struct Point { pub x: f64, pub y: f64 }

impl pgood.InOut for Point { ... }
impl Ord for Point { ... }

/// Straight-line distance.
@pg.fn(name: "geo_distance", immutable, parallel_safe)
@pg.operator(name: "<->", commutator: "<->")
pub fn distance(a: view Point, b: view Point) -> f64 { ... }

@pg.fn(name: "geo_label", immutable)
pub fn label(p: Option<Point>, n: i32) -> str { ... }

@pg.aggregate(name: "geo_centroid", step: centroid_step, finish: centroid_finish, parallel_safe)
@repr(C) @derive(Copy)
pub struct Centroid { pub n: i64, pub sx: f64, pub sy: f64 }
pub fn centroid_step(mut s: Centroid, p: view Point) { ... }
pub fn centroid_finish(s: view Centroid) -> Option<Point> { ... }
```

The previous release also had `geo_old_area`.

### 14.2 Generated Blood

`geo__pgood.blood` and the slot program are shown in 4.2 and 4.3. Glue for the rest, beside `distance` in 5.2:

```blood
// src/geo.blood:20 geo.label
@export("geo_body_label") pub fn pgood_x_label(fcinfo: u64) -> u64 { provide { std.Unsafe, glue.All } { try {
    let p0: Option<Point> = match pgood.arg(fcinfo, 0) { .Some(d) => .Some(pgood.pod<Point>(d)), .None => .None }
    pgood.ret_text(label(p0, pgood.Bits.of_bits<i32>(pgood.required(fcinfo, 1, "geo_label")?)))?
} catch { e => { pgood.hand_over(e)
    0u64 } } } }

// src/geo.blood:23 geo.Centroid, step
@export("geo_body_centroid_step") pub fn pgood_x_centroid_step(fcinfo: u64) -> u64 { provide { std.Unsafe, glue.All } { try {
    let cell = pgood.agg_state(fcinfo, std.mem.size_of<Centroid>())?      // calls AggCheckCallContext
    let st = pgood.pod<Centroid>(cell)
    if pgood.arg(fcinfo, 1) is .Some(d) { centroid_step(mut st, pgood.pod<Point>(d)) }
    std.ffi.MutPtr.from_raw<Centroid>(cell).write(st)
    cell
} catch { e => { pgood.hand_over(e)
    0u64 } } } }

// removed in geo 1.0
@export("geo_body_old_area") pub fn pgood_x_old_area() { provide { std.Unsafe, glue.All } {
    pgood.hand_over(pgood.Error.new(0A000, "function \"geo_old_area\" is not available: it was removed in geo 1.0")) } }
```

`glue.All` stands for the services legal at a SQL function, and `0A000` for the packed code. In the probe these helpers sit in glue and the bodies are named `sql_geo_..`; see [`codegen/common`](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/codegen/common).

### 14.3 Generated C

One entry point per body (5.3) and the magic block. The prototype generator wrote it for the probe.

### 14.4 SQL

```sql
\echo Use "CREATE EXTENSION geo" to load this file. \quit

-- src/geo.blood:7 geo.Point
CREATE TYPE geo_point;
CREATE FUNCTION geo_point_in(cstring) RETURNS geo_point
IMMUTABLE STRICT PARALLEL SAFE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_point_in';
CREATE FUNCTION geo_point_out(geo_point) RETURNS cstring
IMMUTABLE STRICT PARALLEL SAFE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_point_out';
CREATE TYPE geo_point (INTERNALLENGTH = 16, INPUT = geo_point_in, OUTPUT = geo_point_out,
    ALIGNMENT = double, STORAGE = plain);

-- src/geo.blood:15 geo.distance
CREATE FUNCTION geo_distance(a geo_point, b geo_point) RETURNS float8
IMMUTABLE STRICT PARALLEL SAFE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_distance';

-- src/geo.blood:20 geo.label
CREATE FUNCTION geo_label(p geo_point, n int4) RETURNS text
IMMUTABLE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_label';

-- src/geo.blood:14 operator <->
CREATE OPERATOR <-> (FUNCTION = geo_distance, LEFTARG = geo_point, RIGHTARG = geo_point, COMMUTATOR = <->);

-- src/geo.blood:5 @pg.ordered
CREATE FUNCTION geo_point_cmp(a geo_point, b geo_point) RETURNS int4
IMMUTABLE STRICT PARALLEL SAFE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_point_cmp';
-- ... six comparison functions ...
CREATE OPERATOR = (FUNCTION = geo_point_eq, LEFTARG = geo_point, RIGHTARG = geo_point,
    COMMUTATOR = =, NEGATOR = <>, RESTRICT = eqsel, JOIN = eqjoinsel, MERGES);
-- ... five more ...
CREATE OPERATOR FAMILY geo_point_btree_ops USING btree;
CREATE OPERATOR CLASS geo_point_btree_ops DEFAULT FOR TYPE geo_point USING btree FAMILY geo_point_btree_ops AS
    OPERATOR 1 <, OPERATOR 2 <=, OPERATOR 3 =, OPERATOR 4 >=, OPERATOR 5 >,
    FUNCTION 1 geo_point_cmp(geo_point, geo_point);

-- src/geo.blood:23 geo.Centroid
CREATE FUNCTION geo_centroid_step(state internal, p geo_point) RETURNS internal
IMMUTABLE PARALLEL SAFE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_centroid_step';
CREATE FUNCTION geo_centroid_finish(state internal) RETURNS geo_point
IMMUTABLE PARALLEL SAFE LANGUAGE c AS 'MODULE_PATHNAME', 'geo_centroid_finish';
CREATE AGGREGATE geo_centroid(geo_point) (SFUNC = geo_centroid_step, STYPE = internal, SSPACE = 24,
    FINALFUNC = geo_centroid_finish, PARALLEL = SAFE);
```

Statement order here is grouped for reading. The tool's order is that of 8.2.

### 14.5 Results on every major

```text
select '0,0'::geo_point <-> '3,4', geo_label('1,2', 7), geo_label(null, 8);   5|(1.0,2.0)#7|nowhere#8
select geo_label('1,2', null);      ERROR:  argument 2 of function geo_label must not be null
select 'nope'::geo_point;           ERROR:  invalid geo_point: "nope"
explain ... where p = '3,13';       Index Only Scan using t_p_idx on t
select geo_centroid(p) from t;      4.5,1000.5
select geo_old_area('1,1');         ERROR:  function "geo_old_area" is not available: it was removed in geo 1.0
```

The step function, declared as an ordinary function and called outside an aggregate, was refused. `amvalidate` accepted the operator class, and `DROP EXTENSION` left nothing behind.

## 15. Interfaces and conflicts

### 15.1 Needed from other specs

| From | What |
|---|---|
| 01 | `pgsys.NullableDatum`; `pgsys.MAJOR`; the reflection of `FunctionCallInfo` for `raw` |
| 02 | The entry point templates; how glue records a `fails` value; `ToError`; the aggregate context cell |
| 03 | `SqlType` impls and the `Pass` set with an argument and a result helper for each; `InOut`, binary I/O; `StableHash`; enum OIDs |
| 05 | Which parameter types the server supplies; what `_PG_init` and workers need generated |
| 07 | Services legal at each entry; the entry points and companion signatures for hooks and callback tables |
| 06 | The shared lexer and projector; `pgood.toml` keys in section 9; scratch servers for `verify`; the library suffix |

### 15.2 Conflicts with the architecture, settled

00 now says what the last column proposes.

| # | 00 says | Evidence | Proposed change |
|---|---|---|---|
| X1 | 6.4.4: glue calls `pgood.FromDatum` and `pgood.IntoDatum` on the spelled type | Traits cannot declare `needs` (C6, RAN) | Traits only *describe*. Generic functions convert, chosen by the resolved `pass` |
| X2 | 6.4: glue is generated in step 4, SQL in step 6 | X1 makes glue depend on resolved types | Resolve slots before generating glue |
| X3 | 2.1: the author's package has only the author's code | `orphan_impl` (C3, RAN) | The projected copy gains one generated file |
| X4 | 2.1.3: glue is the workspace's one root | The slot program needs `.Stdio`, which glue may not have. Two roots work (C5, RAN) | "Glue is the only root with `ffi`" |
| X5 | 6.3.1: a blanked annotation line becomes `//` | A lone `)` cannot, and detaches the doc (C2, RAN) | Add the rule in 2.4 |
| X6 | 6.4.7: the export list is magic, finfo, `_PG_init` and SQL functions | Removed symbols break upgrade chains (C9, RAN) | Add tombstones |

`strict` in the architecture's example stays valid: it asserts what is now inferred.

## 16. Probes

P1 to P9 are in [`probes/codegen`](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/codegen); the last column names the directory. Each has controls.

| ID | Question | Result | Program |
|---|---|---|---|
| CODEGEN-P1 | What can a deriver see on a function, and can a function take attribute arguments? | RAN: export name, parameters and their options, `fails`, `needs`, doc. Options on the function refused; nothing derived is exported | `derive` |
| CODEGEN-P2 | Which blanked forms does Blood accept? | RAN: `//` lines, blanked parameters, variants, fields and match arms pass, for 16 and 17 from one file, with every column kept. A blank line under a doc fails; the demoted doc passes | `projection` |
| CODEGEN-P3 | Can another package open the author's namespace and use bare names? Orphan rule? Hidden items? Positions of a missing impl? | RAN: yes; rejected; hidden; exact line, column of the call. One missing impl per function is reported | `names` |
| CODEGEN-P4 | Does the `SqlType` trait with no `self`, recursing through `Option` and `Vec`, print shape, size and alignment? Does `sql_cmp` order NaN last? | RAN: yes, both | `types` |
| CODEGEN-P5 | Does the slot program link beside raw code with no Postgres symbols, as a second root? | RAN: yes | `types` |
| CODEGEN-P6 | Can a trait method declare `needs`? | RAN: no, `old_syntax` | `types` |
| CODEGEN-P7 | Versioned libraries, repointing, catalog comparison | RAN on 15 to 19, with three negative controls | `versioned` |
| CODEGEN-P8 | Typed entry points, type, operators, btree class, aggregate, tombstone, magic, exports | RAN on 15 to 19, dev and release; same results | `extension` |
| CODEGEN-P9 | What happens when a released symbol disappears? | RAN on 15 to 19: an upgrade chain fails without a tombstone, completes with one. The first run used `pg_upgrade`, now out of scope | `missing-symbol` |

Open:

| ID | Question | Smallest program | Expected | Fallback |
|---|---|---|---|---|
| CODEGEN-P10 | Are size and alignment of `Pod` types the same on macOS arm64, Linux x86-64 and Linux arm64? | In `types`: agrees with C on macOS arm64, and checks fixed values. Run it on Linux | identical | `_Static_assert` in `entries.c` on the target; refuse cross builds that differ |
| CODEGEN-P11 | Do `combine`, `SERIALFUNC` and `DESERIALFUNC` from `bind.Pack` work in a parallel plan? | P8's aggregate with two workers | same result as serial | `parallel_safe` aggregates need `state: "sql"` |
| CODEGEN-P12 | How do check and build times grow with 1,000 functions in one glue file? | Generated glue, one body edited | near-constant rebuild after an edit | one glue file per author file |
| CODEGEN-P13 | Do `fails` rows with several error types and `Rows` sinks fit the glue form? | `places` and `grid` from 00, section 1.2 | compile and run | one helper per form in `pgood` |
| CODEGEN-P14 | Does the export list hide everything else on Linux with tombstones present? | `extension` on Linux | as on macOS | same as A11 |
| CODEGEN-P15 | Does `CREATE EXTENSION` accept a script with every construct in section 7 on 15 to 19? | In `sql`, RAN on 15 to 19: enum, domain, composite, casts, prefix and qualified operators, procedure, moving and combining aggregate, function options, schemas, tokens. Left: binary I/O, typmod, hash and other operator classes, triggers, ordered-set aggregates | yes | gate the construct |

## 17. Test strategy

- **Golden files.** Each annotation has a small source and its expected glue, C and SQL for 15 and 19. Reviewers read the diffs.
- **Every golden SQL file is installed** on all five majors, assert-enabled builds included, then dropped. `DROP EXTENSION` must leave nothing behind.
- **Rejection suite.** One source per error code. The test checks code, line and column.
- **Graph properties**, on random graphs: every edge respected; the order is unchanged by shuffling the input; a cycle is always reported with a real path.
- **Diff properties.** For random pairs of small schemas, applying the drafted script to the first gives the catalog of the second, or the tool refused. `verify` is the oracle.
- **`verify` negative controls**: one per compared catalog column, and the empty-member case.
- **Upgrade chains** through a release that creates an object and one that removes it.
- **Collector against compiler**: `blood map --sig` over all examples.
- **Opclass checks**: `amvalidate` for each generated class; random values checked for a total order and for equal values hashing equally.

## 18. Work items

| ID | Work | Depends on | Accepted when |
|---|---|---|---|
| CODEGEN-W1 | Move P1 to P9 into `probes/`. Done, on macOS arm64 | AR-1 | one command reproduces them |
| CODEGEN-W2 | Annotation parser and error codes. **Parser, names, keys, value types and places: done** ([`known.blood`](../../tool/source/src/known.blood)). Numbered codes (2.5) and the rules between the options of `@pg.fn`: **done** | TOOLING-5 | rejection suite for section 2 passes |
| CODEGEN-W3 | Collector and item model. **Done**; `items.blood` in `tool/schema` makes SQL objects of them | W2 | agrees with `blood map --sig` on every example |
| CODEGEN-W4 | `SqlType` in `pgood`, sidecar, slot program, error mapping. Owns the trait; impls come with each type in 03 | W3 | missing impl is reported at the author's column |
| CODEGEN-W5 | Glue, entry points, magic, export list, `<ext>_drop_state` | W4, RUNTIME-W4, RUNTIME-W5, TYPES-W3, TOOLING-7 | the example in 14 is generated and passes on 15 to 19 |
| CODEGEN-W6 | Graph, order, renderer for functions, types, custom SQL, schemas | W4 | **done**; annotations feed functions, operators, casts, schemas and custom SQL. Graph properties hold; golden SQL installs |
| CODEGEN-W7 | Operators, casts, ordering, hashing | W5, W6, TYPES-W13 | SQL **done**. `amvalidate` clean |
| CODEGEN-W8 | The `@pg.aggregate` annotation and SQL, all options. TYPES-W15 owns state and glue helpers | W6, TYPES-W15 | SQL **done**, all options. P11 closed; parallel and moving results equal serial ones |
| CODEGEN-W9 | Enums, composites, domains, and the SQL of triggers | W6, TYPES-W7, TYPES-W12 | SQL **done**. Round trips on every major |
| CODEGEN-W10 | Control file, versioned libraries | W6, TOOLING-6 | Control file, library name and refusals **done** (`control.blood`). Upgrade scripts for versioned libraries, and the refusal together with settings or hooks, are to come. P7 with generated files; each refused combination has a test |
| CODEGEN-W11 | Tombstones and surface comparison | W5, W12 | P9 with generated files |
| CODEGEN-W12 | Snapshots and `pgood release` | W6 | an old install script is rebuilt byte for byte |
| CODEGEN-W13 | Diff and drafted scripts, fragments | W14 | diff properties hold |
| CODEGEN-W14 | `verify`, and the refusals in 11.2 and 11.3 | W12, TOOLING-4, TYPES-W13 | all negative controls detected |
| CODEGEN-W15 | `schema`, `expand`, item slices, `--dot` | W6 | a slice replays into a live database |
| CODEGEN-W16 | Separate test SQL | W6, TOOLING-11 | install script is identical in test and release builds |
| CODEGEN-W17 | Close P10, P12 to P15 | W5 | results recorded, or fallbacks adopted |

## 19. Risks

| Risk | Response |
|---|---|
| The collector misreads new Blood syntax | Pinned Blood version; comparison with `blood map` on every check |
| Error mapping parses compiler text | One parser, tested in the conformance suite; ask upstream for structured diagnostics |
| Opening the author's namespace from another package is not documented | P3 is in the conformance suite; fallback is to put slot functions in the sidecar, and full paths in glue |
| Authors remove review markers without reading | `verify` still compares catalogs |
| Tombstones accumulate | `supported_from` |
| Three generated files per item confuse people | `pgood expand ITEM` prints them together with positions |
