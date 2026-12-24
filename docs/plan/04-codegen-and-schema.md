# 04. Code generation and SQL schema

How an author marks SQL-visible items, what the tool generates from the marks, and how that becomes a control file, an install script and upgrade scripts. Serves R2, R8 and R12, with R9 and R10 as constraints. Builds on [00-architecture.md](00-architecture.md).

**Evidence.** Blood 0.0.19, source at commit `ffbc467`; pgrx 0.20.1; Postgres 15.19, 16.15, 17.11, 18.6 and 19rc1. Paths are relative to those repositories. **RAN**: compiled and executed, on macOS arm64 when this was written. The suites that took over from the probes also pass on Linux x86-64 and arm64. **VERIFIED**: read at the cited symbol. **ASSUMED**: has a probe in section 16. `C1` and up are short for `CODEGEN-P1` and up; the programs are in [`probes/codegen`](https://github.com/eeeebbbbrrrr/aorta/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/codegen), and `probes/run codegen` runs them all.

No generator exists yet. Where this document says generated code ran, the code was written by hand in the shape the generator will emit.

## 0. Decisions

| # | Decision | Section |
|---|---|---|
| G1 | A source generator writes the exports. Blood derives cannot, and do not need to. | 1 |
| G2 | Annotations are data for the tool. A misspelled or misplaced one is an error, never ignored. | 2 |
| G3 | A type is found by its full name among the author's types, then in a table of what `aorta` knows. No program runs for it. | 4 |
| G6 | C is a generated entry point with one conversion per SQL type. Every check and every other conversion is in Blood. | 5 |
| G7 | A symbol that any supported SQL may name always exists in the library. If there is no code for it, it is a **tombstone** that raises an error. | 6 |
| G8 | A type is two graph nodes, shell and definition. The graph is then acyclic, and a cycle is an author error. | 8 |
| G9 | Each release commits its install script. aorta writes the upgrade scripts and proves them by comparing catalogs. The author decides what could lose data. | 11 |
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
| `@pg.trigger`, `@pg.event_trigger` | `pub fn` that may take a `pgapi.TriggerData` or `pgsys.EventTriggerData`, and a context | trigger function |
| `@pg.type` | struct | base type, with its I/O functions |
| `@pg.enum` | enum without payloads | `CREATE TYPE ... AS ENUM` |
| `@pg.composite` | struct | `CREATE TYPE ... AS (...)` |
| `@pg.domain` | refined type | `CREATE DOMAIN` |
| `@pg.ordered`, `@pg.hashed` | a `@pg.type` struct | comparison or hash functions, operators, operator class |
| `@pg.aggregate` | the state struct | aggregate and its support functions |
| `@pg.arg` | parameter | name, default, SQL type or `variadic` for one argument |
| `@pg.schema` | `namespace` | SQL schema for the items in it |
| `@pg.defaults` | `namespace` | volatility and parallel safety for all functions of the file that do not say it themselves |
| `@pg.sql`, `@pg.sql_file` | nothing | custom SQL as a graph node |
| `@pg.only` | anything | version gate (00, section 6.3) |
| `@pg.test` | `pub fn` | in-server test (06) |
| `@pg.series` | a state struct with `start` and `next` | set-returning function, one value per call (03, section 10.4) |
| `@pg.label`, `@pg.other` | an enum variant | its SQL label; the variant that receives labels the code does not know |
| `@pg.state`, `@pg.session` | struct, or a function making one | no SQL; state that outlives a call (02, section 6.4) |
| `@pg.export(name:, type:)` | function | no SQL; a C function that Postgres finds in the library by `name`: a worker's main function, `_PG_output_plugin_init`, `_PG_archive_module_init`. `type` is a function type of the headers, with which the signature is compared (docs/callbacks.md) |
| `@pg.settings`, `@pg.guc` | a service, its operations | no SQL; settings of Postgres, defined when the library loads (05, section 4) |
| `@pg.init`, `@pg.hook`, `@pg.worker` | see 05 | no SQL; the tool generates the C entry |

An annotated item must be `pub`: glue lives in another package, and Blood hides `priv` items from it even inside the same namespace (C3, RAN). The tool reports this itself, before Blood does.

### 2.3 `@pg.fn` options

| Option | Default | Notes |
|---|---|---|
| `name: "..."` | the Blood function's name | Over 63 bytes is an error; Postgres would truncate silently. |
| `schema: "..."` | from `@pg.schema`, else the extension's schema | |
| `immutable`, `stable`, `volatile` | `volatile` | `immutable` with `needs { aorta.Spi }` warns. `stable` and `immutable` make the queries of the function read-only (05, section 3). |
| `strict` | inferred | See below. |
| `parallel_safe`, `parallel_restricted`, `parallel_unsafe` | `parallel_unsafe` | Written out in SQL. |
| `leakproof`, `window`, `cost: N`, `rows: N` | off | `rows` only with a set result. |
| `security_definer` | off | Requires `search_path`. Without it, error. |
| `search_path: "..."` | none | Emitted as `SET search_path = ...`. |
| `support: path` | none | A planner support function. Adds a dependency. |
| `returns: "sql type"`, `returns_table: "a, b"` | from the result type | |
| `procedure` | off | `CREATE PROCEDURE`; result must be `()`. Only with it can a parameter be an `aorta.Procedure`, which commits (05, section 3). |
| `requires: [path, "name"]` | none | Extra ordering edges. A name can stand in quotes, and one that nothing has is PG0303 at its own place, with the nearest one. |
| `sql: "..."`, `sql: false` | generated | Replaces or omits the statement. The C entry still exists. |

There is no `raw`: a parameter of the type `std.ffi.MutPtr<pgsys.FunctionCallInfoBaseData>` is the call itself.

**The comment.** The doc comment of an item becomes its `COMMENT ON` in SQL: of a function, a type, an aggregate, a set. Nothing has to be written twice.

**NULL.** If a function has SQL arguments and none is `Option<T>`, it is `STRICT`. Writing `strict` asserts this, and it is an error on a function with an `Option` argument. If some arguments are `Option<T>` and others are not, the function is not `STRICT`, and a NULL for a plain argument raises `22004` before Blood runs. pgrx infers `STRICT` the same way.

### 2.4 Blanking a multi-line annotation

Architecture rule 6.3.1 turns each annotation line into `//` plus spaces. A closing line that is only `)` is too short for `//`. If it is not indented, it becomes a blank line, and a `///` doc above it is then rejected as detached (C2, RAN). So:

> If an annotation contains a line shorter than two characters, the projector also changes each `///` of the doc comment above it to `//` plus one space. Lengths do not change. The docs above an annotation that stands alone, such as `@pg.sql`, always change, since Blood sees nothing there to document.

That compiles (C2, RAN). The cost is that Blood's own hover text loses the doc in that file. The item model keeps it for SQL comments, and `aorta lsp` can restore it. The template style closes on the last argument line, which avoids the case.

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
| PG0107 | something that Aorta understands but cannot build yet |
| PG0108 | layers for callbacks: not `pub`, two for one hook, or a table without a function that Postgres calls unasked (07, section 5.4) |
| PG0201 | a type that SQL does not have |
| PG0301 to PG0313 | SQL objects that cannot be created (section 8) |
| PG0314, PG0315 | custom SQL: a wrong `creates`, or a wrong gate in a file |
| PG0316 | a file that `@pg.sql_file` names is not there |
| PG0317 | a source declares a C symbol that `package.blood` does not name |
| PG0318 | an upgrade script to this version names a C function that neither the library nor an earlier version has |
| PG0319 | the default of a setting is refused by its own check. Found when the library loads |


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

**Checking the collector.** `blood map --sig --json <package>` prints the signature of every public item as text, with modes and `fails` (C3, RAN). Type names are as written, not resolved, so the comparison is between texts. `aorta check` compares these with the collector's view of each annotated function. A mismatch is an Aorta bug and stops the build. If Blood's syntax outgrows the collector, this output is also the fallback source of signatures.

**Result context.** A first parameter of type `aorta.Context` is not an SQL argument (00, section 1.2), nor is a `mut out: aorta.Rows<...>` sink or a parameter type that spec 05 lists as supplied by the server. These few types are matched by full path. That is safe because Blood has no plain type aliases (00, section 2.1).

## 4. Resolving types without running the extension

**The names in the source are enough.** `tool/schema` reads the types as they are written, makes a full name of each (`Point` in the namespace `geo` is `geo.Point`), and looks it up: first among the types that the author annotated (`own.blood`), then in the table of what `aorta` knows (`value.blood`). The answer has the SQL type, what C passes, and the Blood that converts it. An `Option`, a `Vec` or a slice is taken off first.

This needs no trait, no second program, and no build before the glue. A mistake is found before Blood runs, and has the line and column of the type:

```text
src/geo.blood:31:18: no SQL type stands for `Point2`. Give it one with @pg.composite, @pg.enum or @pg.type [PG0201]
```

| What the first plan wanted a program for | How it is answered |
|---|---|
| Names resolve as the author wrote them | Every type of the author's files is known by its full name |
| Size and alignment of a `@repr(C)` struct | Blood lays it out as C does. Only plain fields are allowed in one, and padding is a mistake, so the size is a sum |
| A type of the author's that wraps another | `@pg.domain`, `@pg.composite` and `@pg.type` say what it is |
| A type of another extension | `pgsys.Datum` with `@pg.arg(type: "geometry")` |

**What this cannot see:** a type alias, and a type from another Blood package. Both are "no SQL type stands for". An alias can be written out. For a package that brings its own types, a list that the package ships is the likely way; it is open.

**An SQL type that the author names** with `type:` or `returns:` must be stored as the Blood type is: `varchar` for a `str`, `regclass` for a `pgsys.Oid`. Which ones are alike is a table in `value.blood`. Another one is `PG0106`, because reading an `int4` as a `bytea` crashes the server. A `pgsys.Datum` can be of any type.

The first plan was a pure trait `aorta.SqlType`, evaluated by a small program with one function for each place of a type. It ran as a probe (C3 to C5). It is not built, because it answered nothing that the source does not say.

## 5. Glue and entry points

### 5.1 Arguments go by value

The entry point is the template of [02, section 2.1](02-runtime-safety.md). It passes each argument by value, `int4` as `int32` and so on, and a type held by reference as its `Datum`. A body that needs NULLs or the call context takes `fcinfo` instead. A failure has no return code: glue leaves the error with `aorta.hand_over` (02, section 3.2).

**Alternative: one C signature for every body**, with pointers to the arguments and the result. An earlier version had it, and its C needed no types. Rejected: a body that takes or uses a pointer pays for Blood's whole export boundary, about 13 ns per call (02, section 11). The C still knows only the argument's pass-by-value type, which comes from the resolved slot.

### 5.2 Glue

Architecture section 6.4 has glue call `aorta.FromDatum` on the spelled type. **That cannot work for any type held by reference.** Blood traits are pure: a trait method that declares `needs` is `old_syntax`, "traits are strictly pure" (C6, RAN; `compiler/resolve/items.blood`). Reading memory needs `std.Unsafe`.

So glue calls plain generic functions that may declare `needs`, and the table of 4 says which. 03, section 3.5 has the forms.

```blood
// @generated by aorta 0.1.0 from src/geo.blood; do not edit
namespace geo
// src/geo.blood:14 geo.distance
@export("geo_body_distance") pub fn aorta_x_distance(a0: u64, a1: u64) -> f64 {
    provide { std.Unsafe } { distance(aorta.pod<Point>(a0), aorta.pod<Point>(a1)) } }
```

This form ran on all five majors, dev and release (C8). Rules:

- `@export` works in a section that opens the author's namespace. The *package* is still glue, so architecture rule 2.1.2 holds.
- Generated names start with `aorta_`. The tool rejects author items with that prefix.
- **NULL.** A function whose arguments are all required is `STRICT`, so Postgres skips the call and nothing is tested. Otherwise the body reads `fcinfo`: an optional argument becomes `.None`, and a NULL for a required one fails with `22004`.
- A body that can fail ends in one `catch` that calls `hand_over`. One that calls nothing of Postgres's needs neither.
- `provide` lists every service that is legal at this kind of entry, from the table of 07 section 5.7, so adding a call to the author's function never changes glue. Blood compiles only what is reached. A function with no `needs` gets only what its conversions use.
- `Ffi.symbols` in the glue package lists every exported body. Blood refuses an `@export` name that is missing there (01, RAN).
- Each type in `fails` gets a `catch` arm calling `aorta.ToError` (02).
- A comment gives the author's file and line, for backtraces and review.

The tool compares `blood build --emit-header` output with the expected prototype for every body.

### 5.3 C

```c
/* @generated by aorta 0.1.0 from src/; do not edit */
#include "aorta.h"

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

**Symbols.** `entry_aorta_fn_<function>`, without the namespace. So two functions of one name in one extension are an error that names both places, also if they are in two namespaces. An author never writes a symbol: a changed function gets another name in Blood (11.3), one that is gone or came from C gets a tombstone (6), and C code that looks for a function by its name has `@pg.export`. SQL overloads are separate Blood functions sharing a `name:`.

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
tombstones(V) = symbols that a released script for V names
              - symbols with a body in V
```

A tombstone raises `0A000` and says why: `function geo_old_area was removed after geo 1.0: run ALTER EXTENSION geo UPDATE`. Symbols that only an upgrade script names get one too, but not in the script to the current version: there a name that nobody had is a slip of the author's, and told as PG0318. The name in C can be any, since a script may come from an extension in C or Rust; Blood's side is called `aorta_gone_N`. It is an ordinary entry point whose Blood body fails.

Deleting the record of an old version drops its tombstones.

pgrx has no equivalent that we found.

**Not covered: `pg_upgrade`.** It is out of scope (REQUIREMENTS.md). A function gated to old majors has the same missing-symbol problem there, and the same mechanism would solve it by adding the symbols of every major to the set. One scratch run from 16.15 to 17.11 failed without a tombstone and completed with one; it is not kept as a probe.

## 7. What each annotation generates

SQL names are quoted only when Postgres requires it. Every statement is preceded by `-- src/geo.blood:14 geo.distance`.

### 7.1 Base types

`@pg.type(owned:, name:, align:, storage:, category:, preferred:, delimiter:, analyze:, subscript:)`

The author implements how a value is read from text and written, and if wanted the binary protocol (03, section 9.3). The order in SQL is: shell, support functions, full definition. How the type is stored follows from the struct:

- `@derive(Copy)` alone, a struct of views: `INTERNALLENGTH = variable`, `STORAGE = extended`, and `ALIGNMENT = double` if it has a list of 8-byte numbers. It is read in place (03, section 9.2). `owned:` names the struct that owns the same fields. That both have the same fields is checked here, with the field that is missing.
- `@repr(C) @derive(Copy)`: `INTERNALLENGTH` is the size of the struct, `ALIGNMENT` its alignment, `STORAGE = plain`. Only numbers, `bool` and arrays of these can be fields. **Padding is a mistake at the field**, because Postgres compares and hashes raw bytes in places. The message says how many bytes to fill.
- `@derive(bind.Pack)`: `INTERNALLENGTH = variable`, `STORAGE = extended`.

I/O functions are `IMMUTABLE STRICT PARALLEL SAFE`.

**There is no `@pg.opclass`.** It was planned for the classes of GIN, GiST, SP-GiST and BRIN, and weighed against the three classes of `bloodstore`. Every line of `CREATE OPERATOR CLASS` stays: the number and the operator, the number and the function, what is stored. An annotation saves the argument types of the functions and the `requires` list, and costs a second notation for what every manual and every other extension writes in SQL. The check is there without it. Postgres looks up each function by its exact argument types when the extension is created, and `select bool_and(amvalidate(oid)) from pg_opclass where opcintype = 'bloodstore'::regtype` in a test finds missing functions and wrong types. The classes that nobody wants to write by hand, for `@pg.ordered` and `@pg.hashed`, are generated.

`like:` was planned and dropped: the struct says all of it, and `like: "int4"` on a larger struct would crash the server. `typmod:` was planned and dropped as well: `impl aorta.Modified` says it (03, section 9.3), and aorta writes the functions and the cast.

**Changing a stored type's shape is the author's responsibility.** Aorta does not look at it (11.4).

### 7.2 Operators and casts

```blood
@pg.fn(name: "geo_distance", immutable, parallel_safe)
@pg.operator(name: "<->", commutator: "<->")
pub fn distance(a: view Point, b: view Point) -> f64 { ... }
```

Options: `commutator`, `negator`, `restrict`, `join` (strings, SQL names), `hashes`, `merges`. A binary operator has two arguments, a prefix operator one. Names are checked against Postgres's lexical rules. A `commutator` or `negator` that no extension operator defines is an error unless written `"schema.op"`: Postgres accepts it and leaves a shell operator (C15, RAN).

`@pg.cast(implicit)`, `(assignment)` or `(explicit)`. The source and target come from the slots. `@pg.cast(inout, from: T, to: U)` and `(binary, ...)` need no function.

### 7.3 Ordering and hashing

`@pg.ordered` makes `<type>_cmp`, six comparison functions, six operators with the standard selectivity functions, and a default btree class. **All of them come from one function**, so they cannot disagree. It is `aorta.compare` over the author's `std.Ord` (03, section 9.4). SQL's `=` is `compare == 0`, not `std.Eq`, which says that NaN differs from itself and would spoil an index.

`@pg.hashed` makes the plain and the seeded hash function and a hash class, and adds `HASHES` to `=`. What is hashed is 03, section 9.4.

### 7.4 Aggregates

`@pg.aggregate(name:, space:, hypothetical, sort_operator:, stable, parallel_safe)` stands on the struct that is the state, and the struct's methods are the functions: 03, section 11.3 has them, with an example. They are ordinary Blood, so `blood test` can call them.

The functions of an aggregate are not listed in the annotation. A misspelled `path:` was one more thing to get wrong, and names such as `centroid_step` only repeated what a method says.

- The SQL state is always `internal`. `SSPACE` is the size of a flat state, or `space:`.
- `combine` gives `COMBINEFUNC`, `SERIALFUNC` and `DESERIALFUNC`. `inverse` gives the functions of moving mode. Parameters of `finish` after the state make an ordered-set aggregate.

### 7.5 Enums, composites, domains, triggers

- **`@pg.enum`**: labels are the names of the variants in snake case, or `@pg.label("...")` on the variant. The order is that of the source.
- **`@pg.composite`**: each field is a column.
- **`@pg.domain(check: "...", not_null)`**: `type Percent = i32 where self >= 0 && self <= 100` becomes a domain over the base type. The SQL check is written by hand, because translating the Blood rule could change its meaning.
- **`@pg.trigger`**, **`@pg.event_trigger`**: no arguments in SQL. The tool does not create triggers on tables; authors do that in `@pg.sql`, or users do.

How their values cross is 03, sections 7.6, 7.8 and 10.5.

## 8. The SQL graph

**Exists** in `tool/schema`: `script(extension, entities)` gives the install script, or every mistake with its place. It takes plain values ([`entity.blood`](../../tool/schema/src/entity.blood)), and [`items.blood`](../../tool/schema/src/items.blood) makes them from the annotations. Written differently from this section's first draft:

- A script has headed parts: schemas, types, functions, operators and casts, ordering and hashing, aggregates, the author's SQL. Within a part, statements sort by schema and name, and the functions of a type or an aggregate stay with it. A part repeats where a dependency requires it.
- `requires: [Point]` means everything that the item makes. A table with an index on `Point` then comes after the operator class.
- `creates: [type: Shape, name: "shape"]` gives the SQL name as well, because nothing else knows it.
- A comment in SQL comes from the item's doc, once: on the function rather than on its operator. `\do` in psql shows the function's comment for an operator without one.
- Postgres replaces `MODULE_PATHNAME` and `@extschema@` and drops lines that start with `\echo` before it parses a script, inside strings as well. Names and strings that contain these are written with escapes, so a doc comment or a label cannot be changed by it.
- Postgres makes an operator family with its class, so no family is written.
- Scripts for the example of section 14 and for one with every kind of object installed on 15.19, 16.15, 17.11, 18.6 and 19rc1 against stub libraries. `amvalidate` accepted the classes, and `DROP EXTENSION` left nothing (RAN by hand; `aorta test` cannot install an extension yet).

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
2. Every `Extension { name }` appears in `requires` in `aorta.toml`.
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

`aorta.toml` holds the metadata (06 owns the file; these keys are required):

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

Opt-in, because it is a choice of those who run servers: `--versioned` and `--no-versioned` on `aorta package` and `aorta install`, and `versioned_library = true` in `aorta.toml` for the default. The library is `geo-1.1.so`, and `module_pathname` and the scripts name `$libdir/geo-1.1`. Old and new versions are then on disk together. Scripts name it themselves, because a server has one control file, that of the version installed last, while `geo--1.0.sql` of the version before can still be there.

**Scripts are neutral in a project.** The install script, `sql/released` and the upgrade scripts say `MODULE_PATHNAME`. The name goes in when they are put into a build (`Control.installed`).

**Repointing.** `ALTER EXTENSION UPDATE` does not touch functions the script does not mention, and they keep pointing at the old library. So each upgrade script, in both modes, begins with a statement that aorta adds as it is installed (`Control.installed_step`): it finds the extension's C functions that name another library of the extension, and runs what `pg_get_functiondef` gives for each with the new name. An earlier design appended `CREATE OR REPLACE` with the text of the new install script. That would undo what an administrator has changed, such as the cost, and it would come after statements that may already load the old library. If the name stays the same, nothing is moved. Tombstones are still needed for chains, since every step runs with the newest library. RAN on 15 and 18: both directions, two steps at once, and two databases with different versions (`tool/testing/live/src/versioned_tests.blood`).

**Two versions in one session.** Each runs `_PG_init`. The second would fail where it defines a setting that the first has (V6, RAN), would install every hook twice, and would ask for the same shared memory with another layout. So a library that has a `_PG_init`, which are those with settings, hooks, workers, shared memory or `@pg.init`, first looks at the rendezvous variable `aorta geo`. If another version is there, it raises `55000` before it defines anything, with the hint to reconnect, or to name the new library in `shared_preload_libraries` and restart. Functions and types only: both can be loaded. On Linux the linker gets `-Bsymbolic`, so that each keeps to its own symbols.

Default: one unversioned library. When to choose which is in [the command's README](../../tool/cli/README.md#one-library-or-one-for-each-version).

The library file suffix differs on macOS: 15 looks for `.so`, 16 and later for `.dylib` (C8, RAN). 06 must name the file by asking the installation.

## 10. Several majors

Each major gets its own slots, glue, C, SQL and control file, in `.aorta/pg<V>/`. Three cases:

| Gate | Effect |
|---|---|
| Inside a body, or on a private item | None on SQL. The usual choice. |
| On an annotated item | That object exists only on those majors. |
| Two items, disjoint gates, same SQL identity | One object, two implementations. |

Overlapping gates on one identity are an error, found from the whole model without building every major.

To see where the SQL of two majors differs, compare what `aorta expand 15` and `aorta expand 18` print. There is no command for it. A gate inside a body keeps the same SQL everywhere, which is easier on users, and the body can raise `0A000` where a feature is missing. `pg_upgrade` does not add or drop gated objects when a database changes major; that is out of scope.

## 11. Releases and upgrades

[docs/upgrades.md](../upgrades.md) is what an author reads. pgrx generates install SQL but, as its own guide says, not upgrade scripts, because it does not know what the last release looked like (`docs/src/upgrades.md`). The missing input is a record of each release, so an author's project keeps one.

**aorta writes the upgrade script and proves it (R20). The author decides what could lose data, and owns the script from then on.**

### 11.1 The record

`aorta release` writes the install script itself to `sql/released/geo--1.0.sql`, or one for each major if they differ (`geo--1.0.pg17.sql`). An earlier design had a JSON file with an entry for each object. The script is all that the rest needs: the C symbols are read from it, and a server knows its objects better than we do.

A version that is recorded keeps its SQL. If the source gives other SQL for it, or stores a type in another way, `aorta test` says so, and `aorta release` and `aorta package` refuse. Other comments and blank lines do not count.

### 11.2 What is told

`History` in `tool/project/src/released.blood` finds the scripts `sql/geo--1.0--1.1.sql`. `missing_steps` in `tool/schema/src/released.blood` names those that are missing, so that each recorded version has a way to this one: one script for the end of each way, not one for each version. `aorta test` fails with their names and what each has to do, and `aorta package` refuses. Scripts go into the builds, installs and packages.

### 11.3 A symbol keeps its meaning

If a C function keeps its symbol but takes or returns something else, then between installing the library and `ALTER EXTENSION UPDATE`, old SQL calls new code with the wrong arguments. Nothing detects that at run time. `aorta test` compares the types of each symbol in the old version with those of now, and fails: the author gives the Blood function another name, and keeps the SQL name with `name:`. The old symbol then becomes a tombstone (section 6).

### 11.4 Proving an upgrade

`aorta test` does this for each major that it runs, from each recorded version, unless a name filter was given (`tool/testing/src/upgrade.blood`):

1. A server with the **new** library only. Tombstones make every old install script loadable, so no old checkout is needed.
2. `CREATE EXTENSION geo`, then read the catalogs, and roll back.
3. `CREATE EXTENSION geo VERSION '1.0'`, then `ALTER EXTENSION geo UPDATE`, read them again, and roll back. If a script is missing, the old version is compared as it is, and the differences are the script's to-do list.

Compared are the extension's members in `pg_depend`, and the properties of each with names in place of OIDs: functions, aggregates, types with their labels and columns, tables and views with their indexes, constraints and triggers, operators, operator classes and families, casts, event triggers, comments, privileges and dump settings. A new kind of member is compared by its presence until a line for it is added to that query. An answer without any member is an error, since two empty lists are equal.

**Not covered.** What the scripts do to rows. `@pg.test(upgrade_from: "1.0")` (06) would let an author test that; it is not built. `supported_from` is not built either: an author who gives up on a version deletes its record.

### 11.5 Writing the script

`aorta upgrade` (`tool/testing/src/draft.blood`), on each major:

1. **What there is.** Both versions are created in a server, the new one from a script that notes after each statement which members it made. So every statement of the new install script is known by the objects it makes, also in SQL of the author's own. The server also says what needs what, and gives the names to write. A new column that is `NOT NULL` gets the name of that constraint if it is not the one Postgres would choose, as in a table made with `LIKE`: since 18 the comparison sees it. The same script serves the majors before, which ignore it.
2. **What differs** is the comparison of 11.4. Each difference is one of four: a statement of the new script as it is, the same with `OR REPLACE`, an `ALTER`, or a question.
3. **The order.** First, what has to be replaced is dropped, with all that needs it. If a type or a table is among these, it stays, and the author is asked. Then come the statements of the new script in their order, with each `ALTER` where the object is made. Then what needs everything else, such as the functions of a type and the partner of an operator. Last, what is gone.
4. **The proof.** The script runs, and the catalogs are compared. What Postgres did not change with `OR REPLACE` or has no `ALTER` for on this major is replaced in the next draft. That way there is no table of what each major can do, with one exception: since 17 an operator gets a commutator, a negator, `HASHES` and `MERGES` in place. Without that, a view on it would stop the upgrade.

**Questions** are lines that begin with `-- DECIDE:`. A script with one is not finished: `aorta test` fails, `release` and `package` refuse. Asked is what loses rows or can fail with those that are there, a rename that looks like a drop and a create, the stored form of a type, and SQL that makes no object and that no earlier script had.

**A type with its own functions** can only be dropped with `CASCADE`, since it and its functions need each other. The script first looks whether anything outside the extension needs one of them, and raises an error with its name.

**The stored form** is not in the catalogs. The install script has it in a comment before `CREATE TYPE`, with the fields of the struct and of the structs in it: `-- stored: point (x: f64, y: f64)`. An enum inside such a struct is there by name only.

Tried with pairs of versions that have one of every change (`tool/testing/live/upgrades`): one that needs no answer and ends equal on 15 to 19, one in which all is asked, a table with values, indexes and views of a user's own that goes through the upgrade, and `bloodstore` from a version without GiST.

## 12. Tests

`@pg.test` functions need C entries, so a test build has its own glue and library. Their SQL goes in a separate `geo_tests.sql`, which the harness runs after `CREATE EXTENSION`. It creates functions in schema `aorta_tests`, outside the extension.

The script under test is then byte for byte the script that ships. In pgrx, test functions are extension members during tests.

## 13. Commands and files

| Command | Does |
|---|---|
| `aorta expand [V] [ITEM]` | The install script, or with `--source`, `--glue` and `--c` the rest, all of it or what has a name in it |
| `aorta release` | Record the install script of this version (11.1). `aorta test` then proves upgrades (11.4) |
| `aorta upgrade [FROM]` | Write the upgrade script to this version, and prove it (11.5) |

```text
.aorta/pg17/
  ws/workspace.blood
  ws/geo/...              projected source, plus geo__aorta.blood
  ws/geo_glue/src/glue.blood
  ws/geo_schema/src/main.blood
  ws/{aorta,pgsys}/
  c/entries.c  c/exports.{txt,map}
  out/items.json  out/slots.map.json  out/slots.jsonl
  out/geo.control  out/geo--1.0.sql  out/geo_tests.sql
```

**Order within one major**: project, collect, write sidecar and slots, check the author's package, run slots, build the graph, write glue and C, build, link. SQL is ready before the library is compiled, so `aorta expand` never builds one.

**Caching.** Every generated file is a pure function of the item model, slot results, configuration and tool version, and is rewritten only when its bytes change. Editing a function body changes no generated file.

**Where the code lives.** `tool/schema/`: `annot` (grammar), `collect`, `resolve`, `graph`, `render`, `snapshot`, `diff`, `verify`. All in Blood. `pkg/graph` has a topological sort (`DiGraph.toposort`) but no control over ties, so the ordering in 8.2 is ours. JSON uses `std.Json`.

## 14. End to end

The examples are the end-to-end proof: [`examples/`](../../examples/README.md) has one for each subject, and each passes on 15 to 19, in dev and release builds, on macOS and Linux. `aorta expand` in one of them prints what comes of its source: the SQL, the Blood glue, and the C.

An earlier version of this section had a hand-written `geo` extension, from the time before there was a generator.

## 15. Interfaces and conflicts

### 15.1 Needed from other specs

| From | What |
|---|---|
| 01 | `pgsys.NullableDatum`; `pgsys.MAJOR`; the reflection of `FunctionCallInfo` for `raw` |
| 02 | The entry point templates; how glue records a `fails` value; `ToError`; the aggregate context cell |
| 03 | `SqlType` impls and the `Pass` set with an argument and a result helper for each; `InOut`, binary I/O; `StableHash`; enum OIDs |
| 05 | Which parameter types the server supplies; what `_PG_init` and workers need generated |
| 07 | Services legal at each entry; the entry points and companion signatures for hooks and callback tables |
| 06 | The shared lexer and projector; `aorta.toml` keys in section 9; scratch servers for `verify`; the library suffix |

### 15.2 Conflicts with the architecture, settled

00 now says what the last column proposes.

| # | 00 says | Evidence | Proposed change |
|---|---|---|---|
| X1 | 6.4.4: glue calls `aorta.FromDatum` and `aorta.IntoDatum` on the spelled type | Traits cannot declare `needs` (C6, RAN) | Traits only *describe*. Generic functions convert, chosen by the resolved `pass` |
| X2 | 6.4: glue is generated in step 4, SQL in step 6 | X1 makes glue depend on resolved types | Resolve slots before generating glue |
| X3 | 2.1: the author's package has only the author's code | `orphan_impl` (C3, RAN) | The projected copy gains one generated file |
| X4 | 2.1.3: glue is the workspace's one root | The slot program needs `.Stdio`, which glue may not have. Two roots work (C5, RAN) | "Glue is the only root with `ffi`" |
| X5 | 6.3.1: a blanked annotation line becomes `//` | A lone `)` cannot, and detaches the doc (C2, RAN) | Add the rule in 2.4 |
| X6 | 6.4.7: the export list is magic, finfo, `_PG_init` and SQL functions | Removed symbols break upgrade chains (C9, RAN) | Add tombstones |

`strict` in the architecture's example stays valid: it asserts what is now inferred.

## 16. Probes

P1 to P9 are in [`probes/codegen`](https://github.com/eeeebbbbrrrr/aorta/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/codegen); the last column names the directory. Each has controls.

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
| CODEGEN-P10 | Are size and alignment of an author's fixed types the same on macOS arm64 and Linux x86-64? | RAN: yes, on 15 to 19, dev and release. On Linux arm64 too | `runtime/tests`: `customs`, `shapes`, `fields` |
| CODEGEN-P12 | How do check and build times grow with 1,000 functions in one glue file? | RAN on macOS arm64, 18, with 10, 100 and 1,000 functions. `aorta run` after one body changed: 0.5, 1.0 and 2.5 s. The first `run`: 6, 9 and 23 s. `aorta check` after the change: 0.6 s with 1,000, and a second more after a new function than a full check, which takes 15 s. It was 5, 8 and 20 s until the check kept a store of its own, on Blood's stage. So one glue file stays | generated |
| CODEGEN-P13 | Do several errors in `fails`, and rows that go to a sink, fit the glue? | RAN: yes, on 15 to 19 | `runtime/tests`: `numerics`, `keeping` |
| CODEGEN-P11 | Do states that cross by `bind.Pack` work in a parallel plan? | RAN on 15 to 19: with two workers the result is that of a plain query | `examples/stats`, `examples/bloodstore` |
| CODEGEN-P14 | Does the export list hide everything else on Linux with tombstones present? | RAN on x86-64, 15 to 19, dev and release: the library shows Postgres the entry points, their `pg_finfo` and the magic, those of the function that is gone too, and nothing else | `nm -D` on an extension with a released version |
| CODEGEN-P15 | Does `CREATE EXTENSION` accept a script with every construct in section 7 on 15 to 19? | RAN: yes, with binary I/O, modifiers, operator classes, triggers, ordered and hypothetical sets | `runtime/tests`, `examples` |

None is open.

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
| CODEGEN-W4 | Which SQL type a type is, and its mistakes. By names instead of a trait and a program (4) | W3 | **done**: a type without one is reported at its line and column |
| CODEGEN-W5 | Glue, entry points, magic, export list, the function that drops states | W4, RUNTIME-W4, RUNTIME-W5, TYPES-W3, TOOLING-7 | **done** for every annotation of 2.2 that makes an SQL object. |
| CODEGEN-W6 | Graph, order, renderer for functions, types, custom SQL, schemas | W4 | **done**; annotations feed functions, operators, casts, schemas and custom SQL. Graph properties hold; golden SQL installs |
| CODEGEN-W7 | Operators, casts, ordering, hashing | W5, W6, TYPES-W13 | **done** |
| CODEGEN-W8 | The `@pg.aggregate` annotation and SQL | W6, TYPES-W15 | **done**: the methods of the state (7.4) |
| CODEGEN-W9 | Enums, composites, domains, and the SQL of triggers | W6, TYPES-W7, TYPES-W12 | **done** |
| CODEGEN-W10 | Control file, versioned libraries | W6, TOOLING-6 | **done** (`control.blood`, `versioned_tests.blood`) |
| CODEGEN-W11 | Tombstones and surface comparison | W5, W12 | Tombstones **done** (`released.blood`). Comparing majors needs no code: a `diff` of what `aorta expand` prints (10) |
| CODEGEN-W12 | The record of a release, and `aorta release` | W6 | **done** (11.1) |
| CODEGEN-W13 | Upgrade scripts written from version to version (11.5) | W14 | **done**: equal to a new extension on 15 to 19 for every kind of change that needs no answer; the others are asked |
| CODEGEN-W14 | Proving upgrades, and what is told (11.2 to 11.4) | W12, TOOLING-4, TYPES-W13 | **done**: an upgrade equals a new extension in every example on 15 to 19; a missing comment, function or script is told |
| CODEGEN-W15 | `expand` | W6 | **done** (06). A command `schema`, with slices for a live database and a drawing of the graph, was dropped: `expand` prints the script, and `aorta upgrade` writes and proves what goes into a live database |
| CODEGEN-W16 | Separate test SQL | W6, TOOLING-11 | **done**: a live test compares what `expand` prints with the script that `aorta test` installs, in dev and in release |
| CODEGEN-W17 | Close P10, P12 to P15 | W5 | **done** (16). No fallback was needed. Linux arm64 passes too |

## 19. Risks

| Risk | Response |
|---|---|
| The collector misreads new Blood syntax | Pinned Blood version; comparison with `blood map` on every check |
| Error mapping parses compiler text | One parser, tested in the conformance suite; ask upstream for structured diagnostics |
| Opening the author's namespace from another package is not documented | P3 is in the conformance suite; fallback is to put slot functions in the sidecar, and full paths in glue |
| Authors remove review markers without reading | `verify` still compares catalogs |
| Tombstones accumulate | `supported_from` |
| Three generated files per item confuse people | `aorta expand ITEM` prints them together with positions |
