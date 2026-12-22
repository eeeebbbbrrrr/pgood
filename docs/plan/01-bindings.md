# 01. Bindings generator and the `pgsys` layer

This spec covers R1, R4, R8 (the `pgsys` part), R9 (the generator), R11 (raw hook and callback types), R13 and R15. It follows [00-architecture.md](00-architecture.md). The same run of the generator also writes `pgapi`; [07-rules-and-pgapi.md](07-rules-and-pgapi.md) owns its shape and the rules that drive it.

**Evidence.** Blood 0.0.19, source at commit `ffbc467`; pgrx 0.20.1; Postgres 15.19, 16.15, 17.11, 18.6 and 19rc1, all built with assertions, ICU on in 16 to 19. macOS arm64, Apple clang 17. **Nothing here has run on Linux.**

- **RAN**: compiled and executed, or checked where the text says so.
- **VERIFIED**: read in source, at the symbol cited.
- **ASSUMED**: neither. Each has a probe in [section 13](#13-probes).

To measure the design at full scale, a throwaway script (not Blood, not to be kept) generated complete `pgsys` packages for all five majors from the same clang output the real generator will use. Its header set was pgrx's wrapper headers. All counts and costs below come from that output unless noted. The parts that decide whether Blood can do the job (running clang, reading its output) were run as a Blood program.

## 0. Decisions

| # | Decision | Section |
|---|---|---|
| B1 | Extract declarations with `clang -Xclang -ast-dump=json`. Get every number (size, offset, mask, constant) from small C programs compiled by the same clang. | 2, 3 |
| B2 | The generator runs on the user's machine, once per Postgres install (R15). Its output is cached, never committed or shipped. A compact API index per major is committed for review. | 9 |
| B3 | Only scalars and `u64` addresses cross between Blood and C. Typed pointers exist on the Blood side only. | 4 |
| B4 | Bind everything. Blood compiles only what an extension reaches, so completeness costs an extension about a second. | 8 |
| B5 | One `extern service` per header, gathered in a bundle. | 5.1 |
| B6 | C enums become plain integers. `Oid`, `Datum`, `TransactionId` and a few others become distinct types. | 6.3 |
| B7 | Whole-struct reads for convenience; generated field pointers for writes and dev builds. Field offsets come from C. | 6.2 |
| B8 | Function-like macros become C shims. We do not translate macros into Blood. | 7.3 |
| B9 | Every shim is guarded unless a reviewed rule says otherwise. An analysis tool proposes candidates and rejects bad entries. | 7.2 |
| B10 | Headers are discovered, not listed. | 3.2 |

## 1. What is in the headers

| | 15.19 | 16.15 | 17.11 | 18.6 | 19rc1 |
|---|---|---|---|---|---|
| Distinct functions | 9,368 | 9,692 | 9,887 | 10,275 | 10,503 |
| of these, SQL-callable `Datum f(FunctionCallInfo)` | 2,807 | 2,849 | 2,882 | 2,960 | 3,006 |
| of these, `static inline` | 320 | 515 | 572 | 656 | 741 |
| declared but not exported by `postgres` | 97 | 99 | 104 | 103 | 103 |
| variadic / taking `va_list` | 30 / 7 | 30 / 7 | 30 / 7 | 31 / 7 | 31 / 7 |
| `noreturn` | 30 | 29 | 34 | 35 | 36 |
| **Shims generated** | 6,437 | 6,717 | 6,874 | 7,184 | 7,366 |
| Struct definitions, nested included | 1,358 | 1,393 | 1,423 | 1,476 | 1,515 |
| Union definitions | 34 | 34 | 34 | 38 | 36 |
| Fields | 8,920 | 9,162 | 9,388 | 9,748 | 10,007 |
| Records with a flexible array member | 77 | 79 | 79 | 83 | 87 |
| Records with bitfields / bitfields | 7 / 24 | 7 / 24 | 7 / 24 | 9 / 30 | 10 / 34 |
| Records with an unnamed member | 0 | 0 | 0 | 0 | 4 |
| Enums / enumerators | 249 / 2,937 | 263 / 2,534 | 275 / 2,600 | 289 / 2,697 | 304 / 2,799 |
| Object-like macros, nonempty | 7,212 | 7,276 | 7,409 | 7,591 | 7,708 |
| of these, integer constants | 6,983 | 7,043 | 7,174 | 7,348 | 7,453 |
| of these, string literals | 85 | 87 | 86 | 91 | 98 |
| of these, float or address constants | 33 | 33 | 33 | 33 | 34 |
| of these, need code at run time | 76 | 78 | 83 | 85 | 87 |
| Function-like macros | 1,524 | 1,407 | 1,421 | 1,374 | 1,337 |
| Data globals bound | 573 | 593 | 611 | 664 | 730 |

[PROBES.md](PROBES.md) P5 counts functions with regular expressions over a different header set, so its totals differ by a few percent.

What this says:

- **The surface is large but plain.** Bitfields, unnamed members and `va_list` are rare enough to handle precisely. Flexible arrays and nested anonymous records (190 to 218 per major) are not.
- **About 3,400 of the integer constants are `F_*` OIDs** from `utils/fmgroids.h`, and about 1,400 come from `catalog/pg_*.h`.
- **Macros are shrinking.** Each major turns some into inline functions, which carry types.
- **18.6 has 33 function-pointer globals**, 31 of them hooks, and 77 records with 382 function-pointer fields between them: `FdwRoutine` 45, `TableAmRoutine` 44, `IndexAmRoutine` 26.

### 1.1 Change between majors

| | 15 to 16 | 16 to 17 | 17 to 18 | 18 to 19 |
|---|---|---|---|---|
| Functions removed / added (SQL-callable ones excluded) | 170 / 452 | 119 / 281 | 86 / 396 | 178 / 360 |
| Functions whose type changed | 174 | 134 | 229 | 443 |
| Extern to inline, or back | 2 | 11 | 0 | 13 |
| Records common to both whose layout changed | 125 | 92 | 177 | 136 |
| Fields removed / added in common records | 122 / 241 | 53 / 109 | 109 / 226 | 88 / 169 |

8,874 functions exist in all five majors, and 8,136 of those have one type throughout. 1,363 records exist in all five, and 1,026 have one layout throughout. So most author code needs no version gate, and the code that does cannot avoid it.

### 1.2 Layout depends on more than the major

The same 18.6 headers with `USE_ASSERT_CHECKING` turned off give different layouts for `JumbleState` (48 bytes, not 56) and `MemoryContextMethods` (72, not 80) (RAN). ICU support changes a union inside `pg_locale_struct`. Architecture matters too: `slock_t` is `unsigned char` on x86-64 and `int` on arm64 (VERIFIED, `storage/s_lock.h`), and structs embed it. Development servers are usually assert builds and packaged ones are not. **One set of bindings per major cannot be right for both.** That is the main reason for B2.

## 2. Choosing an extractor

| Approach | For | Against | Verdict |
|---|---|---|---|
| **`clang -ast-dump=json`** | The real C front end. No new dependency: Blood already requires clang 16 or later. Blood reads the output with `std.json.Pull`. | Large output. The schema is not a stable interface. Types arrive as text. No layouts, no macros. | **Chosen**, with section 3's checks |
| libclang called from Blood | Structured types, layouts and macro cursors | No `libclang` headers with Apple's tools; a separate package on Linux; its version can disagree with the `clang` that compiles the shims, a problem pgrx-c-macros spends many checks on. The API passes structs by value, which Blood's externs do not do for parameters (section 4). | Rejected |
| A C or C++ helper on libclang or LibTooling | Same data, our own output format | All of the above, plus a second program to build on the user's machine | Rejected |
| DWARF or BTF | Exact layouts | Release servers are stripped; no macros; no parameter names for external functions; inline functions only where used | Rejected |
| Our own C parser over `clang -E` | No dependence on clang's JSON | Must handle system headers and GNU extensions, and still needs clang for layouts and constants | **Fallback** if the JSON schema breaks |
| `pkg/tree_sitter` | A tested C grammar exists upstream | Blood ships no C table (it needs a prebuilt `.bstb`; VERIFIED, its README). A syntax tree resolves no typedefs. | Rejected |
| `pkg/grammar` | In the Blood repository | It constrains generated text to a grammar. It is not a C front end. | Rejected |

**Cost (RAN).** For 18.6 clang writes 155 MB of JSON in about 0.5 s. A Blood program that starts clang, reads the file and walks every top-level declaration takes under 1 s in total, using about as much memory as the file. Parsing alone took 0.07 s of CPU, because `Pull.skip_value` passes over bodies.

**One trap.** `std.sys.Process.run` captures at most 128 MiB (`std.sys.MAX_CAPTURE_BYTES` in `std/sys/process.blood`) and fails with an `IoError` beyond it. 16, 17 and 18 exceed that. Send clang's output to a file with `Stream.File` (RAN).

## 3. The generator

### 3.1 Package

Three packages in the tool workspace ([PACKAGES.md](PACKAGES.md)):

```text
tool/headers/                 Postgres headers to a model
  src/install.blood           pg_config, flags, SDK, fingerprint
  src/discover.blood          discovery and per-header trial compiles
  src/clang.blood             running clang, reading diagnostics by line
  src/ast.blood               JSON to declarations
  src/ctype.blood             C type text to a type tree
  src/macros.blood            definitions, classification
  src/facts.blood             emit, run and read the fact programs
  src/model.blood             the joined model; everything after this reads only the model
tool/rules/                   load and check rules/ (07)
tool/bindgen/                 model + rules to pgsys, pgapi and C shims
  src/emit_sys.blood  src/emit_api.blood (07)  src/emit_c.blood  src/emit_index.blood
  src/verify.blood            witnesses and tests
  base/                       hand-written parts of pgsys: pgood.Error, Shim, base types
```

Below, "the policy" means the parts of `rules/` that this spec uses: wrapper classes, macro signatures and header exceptions. 07 section 2 defines the files.

Its needs are met by std and pkg: `std.sys.Process`, `std.sys.Fs`, `std.json.Pull`, `std.crypto` hashes and `pkg/toml` (VERIFIED present; process, file and JSON use RAN).

```blood
pub struct Install { pub major: u32, pub version: str, pub include_server: str, pub cppflags: Vec<str>, pub postgres: str }
pub struct Options { pub extra_headers: Vec<str>, pub extra_macros: Vec<MacroSig>, pub out: str }

pub fn bindgen.generate(i: Install, o: Options) -> Report
    needs { std.sys.Fs, std.sys.Process } fails { bindgen.Error }
```

### 3.2 Passes

| # | Pass | Output |
|---|---|---|
| 1 | **Resolve.** `pg_config --version --includedir-server --cppflags --cflags --bindir`. Keep preprocessor flags and an allowlist of flags that affect the ABI. Drop optimization, warning and LTO flags: they may be GCC's. | `Install` |
| 2 | **Discover headers.** Section 3.3. | one umbrella header |
| 3 | **Parse.** `clang -fsyntax-only -Xclang -ast-dump=json`. Any error fails the run. | declarations |
| 4 | **Collect macros.** `clang -E -dD`, tracking line markers for the defining file and applying `#undef`. | macro table |
| 5 | **Classify macros.** Section 3.5. | kinds |
| 6 | **Facts.** Emit C that prints sizes, alignments, offsets, bitfield masks and constants; compile; run. | numbers |
| 7 | **Exports.** Read the symbols `postgres` really exports. | set |
| 8 | **Join** and apply the rules. | `Model` |
| 9 | **Emit** `pgsys`, `pgapi`, C and the index. | files |
| 10 | **Verify.** Section 10. | pass or fail |

Pass 7 matters. About 100 declared functions per major are not in the server: compiler builtins, frontend functions, `_PG_init`. A shim for one would fail the final link. pgrx keeps a blocklist for some of these; a symbol check needs no upkeep.

### 3.3 Header discovery

pgrx keeps a list of about 500 `#include` lines per major. R13 asks for something that is not maintained by hand. RAN on all five majors:

1. Walk `includedir-server` (831 headers in 15, 910 in 19).
2. Skip by pattern: `fe_utils/`, `port/`, `jit/`, `extension/`, `snowball/`, Unicode data tables, Windows headers, `parser/gram.h`. 702 to 770 remain.
3. Compile each alone after `postgres.h`. 6 to 12 fail, all lists meant for inclusion inside a macro (`parser/kwlist.h`, `tcop/cmdtaglist.h`) or frontend headers. Drop them and record why.
4. Compile the rest together. The few conflicts came from the regex library's private headers, `catalog/syscache_ids.h` (no include guard, already included by `utils/syscache.h`) and, in 19, one frontend header. `rules/headers.toml` names these.

This finds every header on pgrx's lists except `jit/jit.h`, `pg_config.h` and two catalog headers my trial pattern wrongly skipped (`pg_foreign_table.h`, `pg_partitioned_table.h`); the real pattern must be narrower. It adds about 200 more.

A header that passes alone but conflicts with the rest and is not in the policy file is an error in PGOOD's CI, and a warning that drops the header on a user's machine. A new minor release must not stop people building.

**Failure modes seen:**

| Problem | Response |
|---|---|
| ICU headers are not installed, but the server was built with ICU. `utils/pg_locale.h` then cannot compile. | Put a stub `unicode/ucol.h` declaring only `UCollator` last on the search path (`-idirafter`). 18.6 parses with it (RAN). Real headers win if present. |
| `pg_config --cppflags` names a macOS SDK that an update removed. | If the `-isysroot` path is missing, use `xcrun --show-sdk-path` and say so. |
| Server headers are absent (no `-dev` package). | Name the missing package for the platform. |

### 3.4 Reading the AST

- **File tracking is stateful.** Clang omits `loc.file` when it equals the previous one, so the reader must visit every location in document order, including those inside nodes it skips. `skip_value` alone is therefore not enough. Scan skipped values for `"file"`.
- **Types are text** (`"bool (*)(struct Node *, void *)"`). `ctype.blood` is a small recursive-descent parser for C type names: base type, pointers, arrays, function types, qualifiers. Typedefs resolve through the typedef table. Records keep their names.
- **Unnamed records** are named `Parent__field`, for example `ExprEvalStep__d`. `typedef struct { .. } X` takes the name `X`.
- **Schema changes.** A missing key that the reader depends on is an error naming the clang version, never a silently absent declaration. Section 10's witnesses catch a changed meaning.

```blood
pub enum CType {
    Void,
    Scalar { name: str },                          // "u32", "bool", "f64"
    Newtype { name: str },                         // Oid, Datum, ...
    Enum { name: str, word: str },
    Record { id: u32 },
    Ptr { to: Box<CType> },
    Array { of: Box<CType>, len: Option<u64> },    // None: flexible
    Fn { params: Vec<CType>, ret: Box<CType>, variadic: bool },
}
```

This declaration is illustrative and has not been compiled.

### 3.5 Classifying macros

Clang decides; we read its diagnostics by line. Each candidate goes on its own line of a generated file compiled with `-ferror-limit=0`:

1. `static inline void f_N(void) { (void)(M); }` fails for macros that are not expressions (34 to 36 per major).
2. `static const char s_N[] = "" M;` succeeds only for string literals.
3. `enum { e_N = _Generic((M), int: 1, unsigned: 1, ..) + 0*!!(M) };` succeeds only for integer constants.
4. `static const __typeof__(M) v_N = M;` succeeds for float and address constants.
5. What is left needs a zero-argument shim: `ProcArrayLock`, `InHotStandby`, `FirstNormalFullTransactionId`.

Four passes over 7,600 macros take about half a second (RAN, all five majors). Order matters: clang folds `!!"text"`, so strings must be removed before the integer test.

## 4. What may cross between Blood and C

This was the biggest surprise. The first full prototype gave typed pointers to `extern` operations, compiled, and then failed on the first Postgres error in a live server.

| Crossing | Result (RAN, dev and release) |
|---|---|
| `MutPtr<T>` argument that is null | **traps** `assertion_failed` |
| `mut MutPtr<T>` still null after the call | **traps** |
| `MutPtr<T>` result that is null | **traps** |
| null `CFn<F>` argument | **traps** |
| `Option<MutPtr<T>>` in any of these | works; null is `.None` |
| `u64` in any of these | works |
| record parameter | passed as `const T *`, not by value |
| record result | returned by value, correctly |
| `mut` record that holds a pointer field | refused when building |
| `MutPtr.read()` or `write()` of a record with null pointer fields | works; `is_null()` is right in release too |
| reading a null pointer global | works |

A trap would be the worst outcome: Postgres returns `NULL` constantly, and a trap skips `defer`. So:

**The wire carries `bool`, integers, floats and `u64` addresses. Nothing else.** Wrappers convert with `.raw()` and `from_raw`. The author sees typed pointers and may pass null.

- Record parameters arrive in C as `const T *` and are dereferenced there. 64 to 96 parameters per major.
- Record results (123 to 138 functions, over 100 of them `ObjectAddress`) go into a `static` in the shim, whose address is returned and read at once.
- `char` maps to `u8` everywhere. C's `char` is signed on macOS and x86-64 and unsigned on Linux arm64; one mapping keeps source portable. Shims take `uint8` and cast.
- `long` maps to `i64`, which is right for both supported platforms and wrong for Windows.

It is also much cheaper. With typed pointers on the wire, a full check of the 18.6 package took 38 to 76 s and 3.4 GB. With `u64` it took 11 s and 1.5 GB, and with one service per header 6.4 s and 1.4 GB.

## 5. Generated Blood

### 5.1 Services

R11 asks that the API not hide behind one catch-all service. Bindgen emits one `extern service` per header and one bundle:

```blood
pub extern service h_access_table {
    fn table_open(relationId: Oid, lockmode: i32, mut ret_: u64) -> i32 = "pgsys_table_open";
    fn table_close(relation: u64, lockmode: i32) -> i32 = "pgsys_table_close";
}
pub bundle Headers = { h_access_table, h_utils_lsyscache, .. }   // 471 in 18.6
pub bundle Raw = { std.Unsafe, Shim, Headers, Globals }
```

`Shim` stays what the other specs use: the short, hand-written service for `frame.c`, `agg_state` and similar.

- A wrapper names only its own header. An author can write `needs { std.Unsafe, pgsys.h_utils_lsyscache }` for a function that only does lookups, and `needs { pgsys.Raw }` when it does not matter. Both forms ran in one extension on 15, 18 and 19.
- A function's service is its header in the **newest supported** major that has it, for `pgsys` and `pgapi` alike. The committed index supplies it, so a build for 15 knows where 19 put the function. 96 functions moved between headers across the five majors (PROBES.md P5), and an author's `needs` row should not break because of that.

### 5.2 Functions

```blood
/// C: Relation table_open(Oid relationId, LOCKMODE lockmode)
/// access/table.h; 15 to 19
pub fn table_open(relationId: Oid, lockmode: i32) -> std.ffi.MutPtr<RelationData>
    needs { std.Unsafe, h_access_table } fails { pgood.Error } {
    let ret_: u64 = 0
    if h_access_table.table_open(relationId, lockmode, mut ret_) != 0 { fail pgood.Error.caught() }
    std.ffi.MutPtr.from_raw(ret_)
}
```

The doc comment carries the C spelling, because Blood has no plain type aliases and `Relation` becomes `MutPtr<RelationData>`.

**This ran.** An extension over the full generated package opened `pg_class`, read `rd_refcnt` by both methods in 6.2, followed `rd_rel` to `relnatts`, read `work_mem`, received a null from `get_rel_name`, and turned `table_open(1)` into the original `XX000: could not open relation with OID 1` with its Postgres source location. The same author source ran on 15.19, 16.15, 17.11, 18.6 and 19rc1 in release, and on 18.6 in dev.

### 5.3 What an author writes (R4)

```blood
Package {
    name: "ext"
    src: "src"
    caps: []
    deps: [Dep { name: "pgood", allow_ffi: true }]
    ffi: Ffi {}
}
```

```blood
priv fn natts(rel: pgsys.Oid) -> i32 needs { pgsys.Raw } fails { pgood.Error } {
    let r = pgsys.table_open(rel, pgsys.AccessShareLock)?
    let form = pgsys.RelationData.rd_rel(r).read()
    let n = pgsys.FormData_pg_class.relnatts(form).read().to_i32()
    pgsys.table_close(r, pgsys.AccessShareLock)?
    n
}
```

- `ffi: Ffi {}` is required because the function holds `std.Unsafe` (architecture A2).
- `needs { pgsys.Raw }` is visible at every level up to the glue.
- Error handling is unchanged. Raw calls return `fails { pgood.Error }` like safe ones.
- A null result is a null pointer. Test it with `.is_null()`. Dereferencing null traps with a message; any other bad address is undefined behavior, as in C.

### 5.4 Names

- C spelling is kept. Blood keywords get the raw prefix: `r#type`, `r#match`.
- Postgres's `String` node is `pgsys.r#String`, because Blood reserves `String` as a hint for `str` (RAN).
- Functions, constants and types share one namespace in Blood, unlike C. No collision appeared in any major. If one does, the type keeps the name and the other gets a trailing `_`, reported in the index.
- `test` blocks share it too: `test "cast"` collides with a function `cast` (RAN). Generated tests go in `pgsys.selftest`.

## 6. Types and values

### 6.1 Records

| C | Blood | Status |
|---|---|---|
| struct | `@derive(Copy) @repr(C) pub struct`, C field order | RAN |
| union | `@repr(C, union)`. Members must be plain C data, which excludes records with zero-length arrays. | RAN |
| anonymous nested record | named `Parent__field` | RAN |
| unnamed member (19 only) | field `anonN`, plus field pointers that skip the level, so `p->x` stays one step | first part RAN |
| flexible array member | **left out of the struct**; a function returns its address | RAN |
| bitfields | bytes, plus getters and `with_` setters from C masks | RAN |
| fixed array | `[T; N]` | RAN |
| pointer to record | `std.ffi.MutPtr<T>`; `const` is dropped and noted in the doc | RAN |
| `void *` | `std.ffi.MutPtr<()>` | RAN |
| function pointer field | bare `std.ffi.CFn<fn(..) -> R>`, tested with `is_null()` | RAN |
| incomplete type | `@derive(Copy) @repr(C) pub struct X { priv opaque_: u8 }` | RAN |

Four rules came from failures, not from documentation:

1. **Opaque types must be `Copy`.** `MutPtr<T>` is `Copy` only if `T` is, so one opaque type otherwise makes every record that points to it unusable.
2. **Function pointers must not be wrapped in `Option` inside a record.** `Option<CFn<..>>` and `MutPtr<fn(..)>` fields pass `check` but fail to lower (`unsupported effects`). The bare form works.
3. **Zero-length arrays are kept out of records**, because of the union rule above. Reading a struct by value loses the array's address anyway, so a pointer function is the right interface.
4. **`@align(N)` is needed** where C's alignment exceeds that of the remaining fields: a dropped flexible array of 8-byte elements, `PGAlignedXLogBlock`, `PGPROC` in 19. N comes from C.

With these rules **every one of the 1,401, 1,434, 1,465, 1,522 and 1,553 records tested had the C size and alignment**, across the five majors (RAN). Six records in 19 involving unnamed members were not covered.

Bitfield storage is the byte span of the masks C reports. Computing it from declared types got `PgAioTargetData` wrong: it packs an 8-bit enum and two `bool` bits into one word.

```blood
@derive(Copy) @repr(C) pub struct ItemIdData { pub bits_0: [u8; 4] }
pub fn ItemIdData.lp_off(s: ItemIdData) -> u32 { std.bytes.load_u32_le(s.bits_0, 0) & 0x7fff }
pub fn ItemIdData.lp_len(s: ItemIdData) -> u32 { (std.bytes.load_u32_le(s.bits_0, 0) >> 17) & 0x7fff }
```

Both platforms are little-endian. A big-endian target is an error.

### 6.2 Fields

```blood
r.read().rd_refcnt                              // read through a copy of the struct
pgsys.RelationData.rd_refcnt(r).read()          // read one field
pgsys.RelationData.rd_refcnt(r).write(n)        // write one field
pgsys.IndexAmRoutine.ambuild(p).write(f)        // fill a callback table
```

```blood
pub fn RelationData.rd_refcnt(p: std.ffi.MutPtr<RelationData>) -> std.ffi.MutPtr<i32> needs { std.Unsafe } {
    std.ffi.MutPtr.from_raw(p.byte_add(24).raw())
}
```

- The offset is the C compiler's, so these are right even if Blood's layout is not.
- `byte_add` traps on null (VERIFIED, `ffi_ptr_step` in `std/ffi/ptr.blood`). Plain addition would yield a small non-null address and a crash.
- In release builds, `r.read().rd_refcnt` compiled to one 4-byte load from offset 24 (RAN, disassembly), so the copy costs nothing. In dev builds the copy is real, and `RelationData` is several hundred bytes.
- About 9,700 of these functions exist for 18.6. `p.at(field)` with field constants was considered and rejected: it needs a new type and reads worse.

### 6.3 Scalars, enums and constants

**Distinct types**, each `@derive(Copy, Eq) @repr(transparent)` with a public word `v`: `Oid`, `Datum`, `TransactionId`, `MultiXactId`, `CommandId`, `XLogRecPtr`. They have different SQL meanings, and 03 needs to tell `Oid` from `u32`. `BlockNumber`, `OffsetNumber`, `AttrNumber`, `LOCKMODE` and `Size` stay plain integers, because authors do arithmetic on them.

**Enums are integers.** Three forms were tried:

| Form | Problem |
|---|---|
| Blood `enum` | C may store a value outside the list, and reading it would be undefined |
| Newtype, or refined type `u32 where ..` | Constants of these types cannot be `match` patterns: only a literal of an integer, `bool` or `char` type can (RAN, both rejected) |
| **`u32` or `i32` constants** | No type safety between enums |

Planner and tree code is mostly `match` on node tags, so that decides it. The doc comment names the C enum. The word is `i32` if any enumerator is negative.

```blood
match pgsys.node_tag(p) {
    pgsys.T_OpExpr => ..
    pgsys.T_FuncExpr => ..
    _ => ..
}
```

The same limit applies to `Oid` constants. `pgsys.INT4OID` is an `Oid`; `pgsys.oid.INT4OID` is the same value as a `u32`, for `match typ.v { pgsys.oid.INT4OID => .. }`.

| Constant | Becomes |
|---|---|
| integer macro, enumerator | `pub const` with the C type's width and sign |
| `*OID`, `F_*` | `Oid`, plus the `pgsys.oid` word |
| float | `f64` |
| string | `str` constant |
| address (`InvalidSnapshot`, `NIL`) | zero-argument function returning a pointer |
| `ERRCODE_*` | `i32`, which 02's `SqlState` wraps |
| needs code (`ProcArrayLock`) | zero-argument shim |

`pgsys.MAJOR` and `pgsys.VERSION_NUM` are generated constants. They cannot select code (PROBES.md P4); `@pg.only` does that.

### 6.4 Globals

`Globals` binds each with `@c_symbol`, and a wrapper returns the address, so `pgsys.work_mem().read()` works as the architecture shows. In release it is a load of the address and a load of the value (RAN).

- **`volatile` globals get C accessors instead** (21 in 18.6: `InterruptPending`, `CritSectionCount`, ..). Blood would emit an ordinary load that LLVM may move out of a loop (02 section 7.2). They return a value: `pgsys.InterruptPending()`.
- Array globals return a pointer to the first element.
- `Ffi.symbols` must list every name, since only a trailing `*` is allowed. A generated list of 664 was accepted (RAN).

### 6.5 Nodes

18.6 has 480 node tags. 468 have a record; the rest are private to a `.c` file or share another's struct (`T_IntList`, `T_OidList`, `T_DistinctExpr`). Inheritance is by first field and at most two levels deep below `NodeTag` in every major checked (15, 18, 19). The bases are `Expr`, `Plan`, `PlanState`, `Path`, `Scan`, `ScanState`, `Join`, `JoinState`, `JoinPath`, `TupleTableSlot` and a few small ones.

```blood
pub trait IsNode { fn tag() -> u32; }     // a concrete node type
pub trait AnyNode { }                     // begins with a NodeTag
pub trait AnyExpr { }                     // begins with an Expr; one such trait per base

pub fn is_a<T: IsNode, S: AnyNode>(p: std.ffi.MutPtr<S>) -> bool needs { std.Unsafe }
pub fn cast<T: IsNode, S: AnyNode>(p: std.ffi.MutPtr<S>) -> Option<std.ffi.MutPtr<T>> needs { std.Unsafe }
pub fn as_node<T: AnyNode>(p: std.ffi.MutPtr<T>) -> std.ffi.MutPtr<Node> needs { std.Unsafe }
pub fn as_expr<T: AnyExpr>(p: std.ffi.MutPtr<T>) -> std.ffi.MutPtr<Expr> needs { std.Unsafe }
```

RAN, with `let v: Option<std.ffi.MutPtr<Var>> = pgsys.cast(p)` inferring both parameters. A single generic trait `Extends<B>` was the first design; two implementations for one type are `ambiguous_impl` (RAN), hence one trait per base.

- `is_a` on null is `false`, as in C.
- `new_node<T>()` is a guarded `palloc0` that sets the tag.
- Tags whose struct is shared get no `IsNode`; compare the tag. The tag-to-struct rule is "same name after `T_`", with exceptions computed from the header, not listed.
- `List` is one struct with three element kinds. Bindgen emits raw access only. 03 and 05 own typed lists.

## 7. Shims

### 7.1 Shape

02 section 2.3 defines the macros. Bindgen writes:

```c
int32
pgsys_table_open(Oid a0, int32 a1, uint64 *r)
{
    PGOOD_TRY();
    *r = (uint64) table_open(a0, (LOCKMODE) a1);
    PGOOD_END();
}
```

- Casts use C's own spelling from the AST, so clang checks every call against the real prototype.
- Compiled with the install's headers and preprocessor flags, `-O2 -ffunction-sections -fvisibility=hidden`.
- All shims for all five majors compiled without an error, using a simplified guard macro (RAN).

**Cost for 18.6 (RAN):** 1 MB of C, about 5 s in one file at `-O2`, a 3.6 MB object. Linked into the test extension with `-dead_strip`, 2 of 7,184 shims remained and the library was 55 KB. So compile them once per install, one object per header in `libpgsys_shims.a`, and let the linker discard the rest. The Linux equivalent, `--gc-sections`, is ASSUMED (BINDINGS-P1).

### 7.2 Which functions need no guard

Each function's rule may set `wrapper = "nothrow"` or `"cleanup"`; without one it is guarded (07 section 3.2). A rule is data with a reason and evidence, not code.

**A tool checks them.** The prototype disassembled each server, built the call graph and asked whether a function can reach `errstart`, `errfinish`, `pg_re_throw`, `siglongjmp` or an indirect call. RAN:

| | 15.19 | 18.6 | 19rc1 |
|---|---|---|---|
| Extern functions examined | 6,034 | 6,443 | 6,544 |
| **Provably cannot throw** | 740 | 740 | 726 |
| Cannot throw directly, but reach an indirect call | 591 | 1,012 | 1,031 |

604 are provable in all three.

- Only about one function in nine is provably safe. Guarding by default is right.
- Intuition is unreliable. `bms_is_member`, `BufferGetBlockNumber`, `pg_mblen` and `RelationClose` look harmless, and the audit could prove none of them safe: each reaches a throw or an indirect call.
- The proof covers one build. An assert build is not a release build, and inline functions need the same check on the compiled shims. So the tool **vetoes and suggests**; a person adds the entry, with a reason. An entry the tool cannot prove needs a stated argument and a second reviewer.
- 02's assertion-build handler catches what both miss.
- `tool/analyze` will work from source instead (07 section 4). Clang over the whole 18.6 backend gave the same kind of graph in 16 s (F9), and source also shows null returns, allocation and assertions, which a disassembly does not.

`palloc` and `MemoryContextSwitchTo` show both ends. `palloc` stays guarded, since it can fail. `MemoryContextSwitchTo` is an inline assignment and goes on the list.

**Omitted entirely:** `errstart` and its family, functions using `va_list`, frontend entry points and `*Main` functions. Other `noreturn` functions, such as `proc_exit`, keep a guarded shim whose Blood return type is `()`.

**Variadic functions** are 21 to 31 per major, mostly `errmsg` and `printf` variants. `appendStringInfo` and `psprintf` are left out: a Blood string goes in through `appendBinaryStringInfo`.

### 7.3 Function-like macros

pgrx-c-macros translates C macros into Rust. It is about 48,000 lines and refuses what it cannot prove. We do not need it. Every Postgres call already goes through C, so a macro becomes a shim and clang interprets it:

```c
int32
pgsys_PageGetItemId(uint64 a0, uint16 a1, uint64 *r)
{
    PGOOD_TRY();
    *r = (uint64) PageGetItemId((Page) a0, (OffsetNumber) a1);
    PGOOD_END();
}
```

The one missing fact is parameter types. Sources, in order:

1. **Borrow them from a newer major.** 258 of 15's function-like macros are functions in a later one, including the whole `VARATT` family and `TupleDescAttr`; 102 of 16's, 101 of 17's, 41 of 18's (RAN). The signature comes from the committed index, and this gives the author one name across majors.
2. **`rules/macros.toml`**, for the rest worth having: `ItemIdGetOffset = "unsigned (ItemId itemId)"`. If clang rejects the shim, the entry is wrong. CI requires each entry to compile on every major where the macro exists.
3. **The author's own**, in `pgood.toml` under `[bindings] macros`, in the same form.

Thirteen common macros and macro-like calls, including `VARSIZE_ANY`, `GETSTRUCT`, `heap_getattr` and `PG_GETARG_TEXT_PP`, compiled this way from one source on all five majors (RAN). `__auto_type v = (0, MACRO(..))` finds the result type; the comma is needed because a bitfield cannot initialize `__auto_type` directly.

Not bound: 104 statement macros such as `PG_TRY` and `foreach`, and those that paste tokens. The index lists each unbound macro with a reason.

**Cost.** A call per `ItemIdGetOffset` is acceptable for raw code. Tight loops over varlena headers or page items should use a batched shim (02) or a field read. If profiles show a need, a macro can be hand-written in `pgood` and tested against its shim. 03 does this for varlena headers.

### 7.4 Calling and supplying function pointers

- **Calling one** (a hook's previous value, `amroutine->ambuild`) can throw, so it needs a guard. Bindgen emits `pgsys.call.<typedef>(f, args)`, a guarded shim per function-pointer type. 18.6 has 284 distinct types among record fields. A null pointer returns an error, not a crash.
- **Supplying one** is 04 and 05's: glue writes a C wrapper and hands its address over as a `CFn`. Bindgen gives them the C types (section 11).
- **SQL-callable builtins** (`int4pl` and about 2,960 others) need no shim each. A `Builtins` service returns their addresses through `@c_symbol`, for use with `pgsys.DirectFunctionCall2Coll`. ASSUMED (BINDINGS-P5).

## 8. Cost to an extension

The question was whether complete bindings are affordable or must be pruned. For the full 18.6 package (5.5 MB of Blood: 7,184 functions, 9,706 field functions, 1,522 records, 11,447 constants, 664 globals), RAN:

| | Time | Memory | Store |
|---|---|---|---|
| `blood check ext`, cold | 1.1 s | 560 MB | under 1 MB |
| `blood build ext --emit staticlib --dev`, cold | 1.7 s | 446 MB | 117 MB |
| The same after an edit to the extension | 0.3 to 0.4 s | 210 MB | |
| Release after dev | 0.2 s | 185 MB | |
| `blood check` of the **whole workspace**, cold | 6.4 s | 1.4 GB | about 300 MB in the first prototype |

**Blood checks only what is reached.** So bind everything, and never check the whole workspace on a user's machine. `pgood check` must name the author's package and glue. Checking all of `pgsys` belongs in PGOOD's CI. The same holds with `pgapi` on top: 484 services and 7,365 operations over the real 18.6 signatures check in 2.3 to 2.8 s, and an extension that uses one of them builds in 1.4 s cold and 0.25 s after an edit (F8, RAN).

One caution: a single generated `test` with 1,522 checks crashed the compiler with a stack overflow. Generated functions are limited to 40 statements.

## 9. Where output lives

| Option | For | Against | Verdict |
|---|---|---|---|
| Commit generated bindings per major and ship them | Reviewable; no generator on the user's machine; same everywhere | **Wrong layouts** for some builds (1.2). About 6.5 MB per major per platform in the repository. Tied to the minor release and options we happened to use. | Rejected |
| Ship them and refuse on a mismatch | Safe | Refuses assert builds, which are the normal development server | Rejected |
| Commit names and signatures per major, ship layout facts for common builds, regenerate only the facts on a mismatch | Most of the output is reviewable; clang alone is needed on a mismatch | R15 rules out shipping. Two paths to the same output, and the rarely used one breaks first. Signatures vary by build too (`AssertTransactionIdInAllowableRange` exists only with assertions). | Rejected |
| **Generate per install, commit an index** | Always matches the server; author headers and macros work the same way; no layout drift | The generator must work on users' machines | **Chosen** |

The generator needs only clang, which Blood needs already. Expect a few seconds, mostly compiling shims, once per install.

```text
<pgood home>/bindings/<fingerprint>/
  pgsys/package.blood
  pgsys/src/<header path>.blood      one file per header: types, constants, functions
  pgsys/src/{services,globals,oid,nodes,call,selftest}.blood
  c/<header path>.c                  shims
  pgapi/                             package.blood and one file per header (07)
  libpgsys_shims.a
  model.json                         for 04 and 05
  report.txt                         everything not bound, and why
```

In the repository, `tool/bindgen/base/` holds the hand-written part (`pgood.Error`, `Shim`, base types) and `rules/api/pg15.txt` to `pg19.txt` the index.

### 9.1 The index

One sorted line per item, about 30,000 for 18.6, generated from a release-configuration build:

```text
fn    access/table.h  table_open(Oid relationId, LOCKMODE lockmode) -> Relation  guarded
rec   utils/rel.h     RelationData.rd_refcnt: int
macro storage/itemid.h  ItemIdGetOffset(ItemId) -> unsigned  policy
none  utils/elog.h    errstart  omit: raise errors through pgood
```

Sizes and offsets are left out, because they depend on the build. The index has three uses:

1. **Review.** A new minor or a generator change shows up as a readable diff.
2. **Diagnostics.** When code for 17 names something that exists only in 18, the tool says so: `pgsys.foo was added in 18; gate this with @pg.only(min: 18)`. It can do the same for changed signatures. 06 owns the message.
3. **Borrowed macro signatures** (7.3).

### 9.2 Fingerprint and regeneration

The key is a hash of: `pg_config` output, the contents of every header clang read, the clang version, the generator version, the rule files and the author's `[bindings]` section. For a quick check, store each header's size and modification time and hash only when one changes.

A change regenerates everything, since extraction takes about 2 s. Then only files whose bytes differ are written and only their shims recompiled. One Blood file per header keeps a change local, and Blood's own store handles the rest.

Two projects using the same install share an entry. `[bindings]` options produce a separate one.

```toml
[bindings]
headers = ["postgis/liblwgeom.h"]
include_dirs = ["/usr/include/postgis"]
macros = { MY_FLAG_IS_SET = "bool (int flags)" }
```

Symbols from added headers must come from `postgres` or a library the author links; pass 7 checks the first and reports the rest.

## 10. Verification

| Check | When | Catches |
|---|---|---|
| `_Static_assert` on size, alignment and every offset, in each shim file | every shim compile | stale cache, wrong flags |
| **Type witnesses**: for each function, `_Static_assert(__builtin_types_compatible_p(__typeof__(&table_open), Relation (*)(Oid, LOCKMODE)))`, with the right side printed from **our** type tree | every generation | errors in the type parser, changes in clang's JSON |
| The same for every field | every generation | same |
| `size_of` and `align_of` in Blood against C | PGOOD CI, all majors | Blood layout changes. RAN, all pass. |
| C fills a record with a pattern and Blood reads each field, both ways | PGOOD CI | field order or offset errors. Not yet run. |
| Full `blood check` of `pgsys` | PGOOD CI | anything unreached by examples |
| Live test: open a relation, read fields, get a null, catch an error | CI, every major, dev and release | wire errors. RAN. |
| Nothrow audit (7.2) | CI, every major | bad policy entries |
| Two generations are byte-identical | CI | nondeterminism |

The witness check is the answer to an unstable JSON schema: the parser's result is proved against the compiler by a route that does not use the JSON.

## 11. The model file

04 and 05 must not parse headers. `model.json` holds, for one install:

- every function-pointer typedef and hook variable with C and Blood parameter types (29, 30, 30, 33 and 37 hook variables in the five majors' server headers)
- every record with function-pointer fields, in member order, marking which are optional where the rules say so: `IndexAmRoutine`, `TableAmRoutine`, `FdwRoutine`, `TsmRoutine`, `CustomScanMethods`, `OutputPluginCallbacks` and the rest
- syscache identifiers and catalog struct columns
- node tags with struct and base
- shim class of every function
- `DLSUFFIX`, which is `.so` in 15 and `.dylib` from 16 on macOS (RAN: 15 would not load a `.dylib` by base name)

C does not say whether a callback is required. For 05's "missing required member" error, that fact comes from the rules (07 section 3.4).

## 12. Platforms

| | macOS arm64 | Linux |
|---|---|---|
| Status | RAN | ASSUMED throughout |
| `char` | signed | unsigned on arm64; both map to `u8` |
| Reading exports | Mach-O | ELF `.dynsym` |
| Discarding shims | `-dead_strip` | `--gc-sections` |
| Undefined symbols | linker, with `-bundle_loader` | the tool, from pass 7's set |
| Server built with GCC | no | common; keep only ABI flags from `pg_config --cflags` |

`pkg/binfmt` has ELF and Mach-O readers (VERIFIED present; use for symbol tables ASSUMED). `nm` is the fallback, and comes with the compilers.

The generator binds the host only. Cross-compilation would need the fact programs to run elsewhere; reading constants from the object file instead would remove that limit, but nothing requires it now.

## 13. Probes

Done, on macOS arm64. Programs are in local scratch space; BINDINGS-W1 moves them into `probes/`.

| Topic | Result |
|---|---|
| Blood runs clang and parses 155 MB of JSON | RAN: under 1 s |
| Record size and alignment, five majors | RAN: all match (6.1) |
| Null and record crossings | RAN: section 4 |
| Constants, classification, five majors | RAN |
| Complete bindings compile, link and run, five majors | RAN |
| Node traits, bitfield accessors, dev and release | RAN |
| Header discovery, five majors | RAN |
| Call-graph audit, 15, 18, 19 | RAN |
| Layout differs without assertions | RAN on 18.6 |

Open:

| ID | Question | Smallest program | Expected | If not |
|---|---|---|---|---|
| BINDINGS-P1 | Does all of this hold on Linux x86-64 and arm64? | The generator, layout tests and live test with distribution packages | same results | per-platform fixes in passes 1 and 7; `nm`; one shim object per function |
| BINDINGS-P2 | Is the JSON usable from clang 16 to the newest release? | Pass 3 and the witnesses under each version | witnesses pass | per-version readers, or the parser over `clang -E` |
| BINDINGS-P3 | Do type witnesses hold for all functions and fields? | Generate them for five majors | no failures | list exceptions; each is a parser bug or a documented C quirk |
| BINDINGS-P4 | Do field offsets agree between Blood and C? | Fill in C, read in Blood, and the reverse | all agree | reads go through field pointers, never whole structs |
| BINDINGS-P5 | Can one service hold about 3,000 `@c_symbol` functions? | `Builtins` for 18.6; call `int4pl` | builds; unreached names not linked | C table from name to address |
| BINDINGS-P6 | Do guarded function-pointer callers work? | Call a saved `planner_hook` and one that throws | value or `fails` | hand-written callers for hooks only |
| BINDINGS-P7 | Does the generator handle flags from GCC-built servers? | `pg_config` from Debian, Ubuntu and PGDG packages | parses with filtered flags | per-flag denylist |
| BINDINGS-P8 | Are layouts right for unnamed members in 19? | The six skipped records | match | field pointers only |
| BINDINGS-P9 | Is the C type parser fast and complete in Blood? | `ctype.blood` over all type strings of five majors | under 0.5 s, no failures | cache by string |

## 14. Work items

| ID | Work | Depends on | Accepted when |
|---|---|---|---|
| BINDINGS-W1 | Move the finished probes into `probes/bindings` | none | one command reproduces every RAN claim here |
| BINDINGS-W2 | `install`, `headers`, `clang`, `ast`, `ctype` | none | all declarations of five majors parsed; P2, P3, P9 closed |
| BINDINGS-W3 | `macros`, `facts` | W2 | classification counts match section 1 or the difference is explained |
| BINDINGS-W4 | `model`, export check, `model.json` | W2, W3 | holds every item section 11 lists, for five majors |
| BINDINGS-W5 | Emit types, constants, fields, globals | W4 | layout tests pass on five majors; P4, P8 closed |
| BINDINGS-W6 | Emit services, wrappers, shims | W4, RUNTIME-W3 | live test passes on five majors; no unguarded function outside the policy |
| BINDINGS-W7 | Nodes and casting | W5 | every tag with a struct casts; shared tags compare |
| BINDINGS-W8 | Nothrow audit of the compiled server and shims | W6, RULES-W3 | CI rejects a deliberately wrong nothrow rule |
| BINDINGS-W9 | Macro shims: borrowed, policy, author-supplied | W6, W10 | the `VARATT` family has one signature on all five majors |
| BINDINGS-W10 | API index and its diff in CI | W4 | adding a minor release yields a reviewable diff |
| BINDINGS-W11 | Cache, fingerprint, `[bindings]` | W6, TOOLING-6 | changing one header recompiles only its shims; switching between assert and release servers never mixes bindings |
| BINDINGS-W12 | Function-pointer callers, `Builtins` | W6 | P5, P6 closed |
| BINDINGS-W13 | Linux | W6 | P1, P7 closed in CI on both architectures |
| BINDINGS-W14 | Reference page listing unbound items and reasons | W10 | generated from the index |

## 15. Conflicts, settled

| # | Was | Settled as |
|---|---|---|
| X1 | 00 and 06 shipped bindings for every major | Generated per install (R15). 00 sections 2 and 7 and 06 sections 6 and 12 follow this spec. |
| X2 | 00 put every bound function in one `Shim` service | `Shim` holds only the hand-written calls. Generated functions go in per-header services, gathered in `Headers` and `Raw`. |
| X3 | `pgood check` checked a whole workspace | It names the author's package and glue. |
| X4 | Some specs passed typed pointers | Section 4 is a rule for every shim, hand-written ones included: addresses cross as `u64`. |
| X5 | 05 named a C typedef as a Blood type | Glue writes out the `CFn<fn(..)>` type from the model. |

### Needed from others

| Spec | Need |
|---|---|
| 02 | Final guard macros (RUNTIME-W3); the hand-written `Shim` operations; which functions must be in the cleanup class |
| 03 | The varlena operations it wants batched; typed lists |
| 04 | Its use of `model.json`; `Ffi.symbols` in glue must list exported bodies, because an `@export` name not listed there is refused (RAN) |
| 07 | Rules for every item; required members of each callback table |
| 06 | Cache location, `[bindings]` in `pgood.toml`, link flags, version-gate messages built on the index |

## 16. Risks

| Risk | Response |
|---|---|
| Clang changes its JSON | Witnesses fail loudly; version matrix in CI; the `clang -E` parser as fallback |
| A Postgres minor breaks generation for users | A conflicting header is dropped with a warning; minors are tested as they appear |
| Raw enums let authors mix them up | Documented; `pgood` uses real enums |
| `MutPtr` drops `const` | Documented; writing through one is already raw code |
| Blood changes how records or nulls cross | Section 4 is a conformance probe, and the wire uses only scalars |
| Someone reads a large struct in a dev-build loop | Field pointers; noted in the raw-access guide |
