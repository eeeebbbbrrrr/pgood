# 01. Bindings generator and the `pgsys` layer

This spec covers R1, R4, R8 (the `pgsys` part), R9 (the generator), R11 (raw hook and callback types), R13 and R15. It follows [00-architecture.md](00-architecture.md). The same run of the generator also writes `pgapi`; [07-rules-and-pgapi.md](07-rules-and-pgapi.md) owns its shape and the rules that drive it.

**Evidence.** Blood 0.0.19, source at commit `ffbc467`; pgrx 0.20.1; Postgres 15.19, 16.15, 17.11, 18.6 and 19rc1, all built with assertions, ICU on in 16 to 19. macOS arm64, Apple clang 17. The same probes ran on Linux x86-64 (Debian 13, clang 19) against PGDG's 15.20, 16.16, 17.12, 18.7 and 19.0: packaged release builds, stripped, made with GCC. A RAN claim that a probe of [section 13](#13-probes) covers holds on both, unless it names a platform; other RAN claims are from macOS only. **Nothing here has run on Linux arm64.** Tables give the macOS numbers.

- **RAN**: compiled and executed. The checks worth keeping are tests in `tool/headers` and `tool/bindgen`.
- **VERIFIED**: read in source, at the symbol cited.
- **ASSUMED**: neither. Each has a probe in [section 13](#13-probes).

To measure the design at full scale, a small generator in Blood ([`tool/bindgen`](../../tool/bindgen/)) writes complete `pgsys` packages for all five majors from clang's output. BINDINGS-W2 starts from it. It binds every header that section 3.3 discovers, about 200 more than pgrx's lists. All counts and costs below come from it unless noted.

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
| B8 | Function-like macros become C wrappers. We do not translate macros into Blood. | 7.3 |
| B9 | Every wrapper is guarded unless a reviewed rule says otherwise. An analysis tool proposes candidates and rejects bad entries. | 7.2 |
| B10 | Headers are discovered, not listed. | 3.2 |

## 1. What is in the headers

| | 15.19 | 16.15 | 17.11 | 18.6 | 19rc1 |
|---|---|---|---|---|---|
| Headers | 694 | 704 | 720 | 743 | 755 |
| Distinct functions | 9,836 | 10,351 | 10,633 | 11,046 | 11,321 |
| of these, SQL-callable `Datum f(FunctionCallInfo)` | 2,807 | 2,849 | 2,882 | 2,960 | 3,006 |
| of these, `static inline` | 374 | 613 | 665 | 751 | 855 |
| declared but not exported by `postgres` | 128 | 132 | 136 | 136 | 146 |
| variadic / taking `va_list` | 31 / 8 | 32 / 8 | 32 / 8 | 33 / 8 | 33 / 8 |
| `noreturn` | 33 | 32 | 38 | 39 | 40 |
| **Wrappers generated** | 6,889 | 7,346 | 7,591 | 7,925 | 8,133 |
| Struct definitions, nested included | 1,442 | 1,481 | 1,514 | 1,571 | 1,613 |
| Union definitions | 42 | 42 | 42 | 46 | 44 |
| Fields | 9,380 | 9,636 | 9,874 | 10,265 | 10,544 |
| Records with a flexible array member | 85 | 87 | 86 | 90 | 94 |
| Records with bitfields / bitfields | 14 / 46 | 14 / 46 | 14 / 46 | 16 / 52 | 17 / 57 |
| Records with an unnamed member | 0 | 0 | 0 | 0 | 4 |
| Enums / enumerators | 275 / 3,113 | 290 / 2,720 | 306 / 2,866 | 320 / 2,968 | 337 / 3,085 |
| Object-like macros, nonempty | 7,371 | 7,442 | 7,583 | 7,774 | 7,907 |
| of these, integer constants | 7,130 | 7,197 | 7,332 | 7,513 | 7,632 |
| of these, string literals | 91 | 93 | 95 | 101 | 111 |
| of these, float or address constants | 34 | 34 | 34 | 34 | 35 |
| of these, need code at run time | 79 | 81 | 84 | 86 | 88 |
| of these, not expressions | 37 | 37 | 38 | 40 | 41 |
| Function-like macros | 1,770 | 1,631 | 1,649 | 1,607 | 1,575 |
| Data globals bound | 606 | 631 | 650 | 705 | 772 |

RAN ([`extract`](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/bindings/extract)), for macOS arm64 with assertions; other builds differ slightly. On Linux 18.7 gives 11,093 functions, 1,645 records and 712 globals. [PROBES.md](PROBES.md) P5 counts functions with regular expressions over a different header set, so its totals differ by a few percent.

What this says:

- **The surface is large but plain.** Bitfields, unnamed members and `va_list` are rare enough to handle precisely. Flexible arrays (85 to 94 records per major) and records without a name (101 to 122) are not.
- **About 3,400 of the integer constants are `F_*` OIDs** from `utils/fmgroids.h`, and about 1,400 come from `catalog/pg_*.h`.
- **Macros are shrinking.** Each major turns some into inline functions, which carry types.
- **18.6 has 34 function-pointer globals**, most of them hooks, and 87 records with 423 function-pointer fields between them: `FdwRoutine` 45, `TableAmRoutine` 44, `IndexAmRoutine` 26.

### 1.1 Change between majors

| | 15 to 16 | 16 to 17 | 17 to 18 | 18 to 19 |
|---|---|---|---|---|
| Functions removed / added (SQL-callable ones excluded) | 127 / 600 | 124 / 373 | 96 / 431 | 185 / 414 |
| Functions whose type changed | 184 | 152 | 268 | 491 |
| Extern to inline, or back | 2 | 11 | 0 | 13 |
| Records common to both whose layout changed | 131 | 94 | 188 | 148 |
| Fields removed / added in common records | 124 / 241 | 52 / 113 | 110 / 242 | 96 / 199 |

9,372 functions exist in all five majors, and 8,566 of those have one type throughout. 1,349 records exist in all five, and 999 have one layout throughout (RAN, [`majors`](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/bindings/majors)). So most author code needs no version gate, and the code that does cannot avoid it.

### 1.2 Layout depends on more than the major

The same headers with only `USE_ASSERT_CHECKING` turned off give different layouts for `MemoryContextMethods` in every major (72 bytes, not 80, in 18.6), `MemoryChunk` from 16 (8, not 16) and `JumbleState` from 18 (48, not 56). They also declare 13 to 18 fewer or different functions. ICU support changes a record inside `pg_locale_struct` (RAN, [`variants`](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/bindings/variants)). Architecture matters too: `slock_t` is `unsigned char` on x86-64 and `int` on arm64 (VERIFIED, `storage/s_lock.h`), and structs embed it. Development servers are usually assert builds and packaged ones are not. **One set of bindings per major cannot be right for both.** That is the main reason for B2.

## 2. Choosing an extractor

| Approach | For | Against | Verdict |
|---|---|---|---|
| **`clang -ast-dump=json`** | The real C front end. No new dependency: Blood already requires clang 16 or later. Blood reads the output with `std.json.Pull`. | Large output. The schema is not a stable interface. Types arrive as text. No layouts, no macros. | **Chosen**, with section 3's checks |
| libclang called from Blood | Structured types, layouts and macro cursors | No `libclang` headers with Apple's tools; a separate package on Linux; its version can disagree with the `clang` that compiles the wrappers, a problem pgrx-c-macros spends many checks on. The API passes structs by value, which Blood's externs do not do for parameters (section 4). | Rejected |
| A C or C++ helper on libclang or LibTooling | Same data, our own output format | All of the above, plus a second program to build on the user's machine | Rejected |
| DWARF or BTF | Exact layouts | Release servers are stripped; no macros; no parameter names for external functions; inline functions only where used | Rejected |
| Our own C parser over `clang -E` | No dependence on clang's JSON | Must handle system headers and GNU extensions, and still needs clang for layouts and constants | **Fallback** if the JSON schema breaks |
| `pkg/tree_sitter` | A tested C grammar exists upstream | Blood ships no C table (it needs a prebuilt `.bstb`; VERIFIED, its README). A syntax tree resolves no typedefs. | Rejected |
| `pkg/grammar` | In the Blood repository | It constrains generated text to a grammar. It is not a C front end. | Rejected |

**Cost (RAN).** Blood reads this output easily, so clang's output needs no filtering and the reader needs no streaming. For 18.6 clang writes 422 MB of JSON:

| Reading 422 MB in Blood 0.0.19, 22,388 top-level nodes | Time | Memory |
|---|---|---|
| `Fs.mmap_ro_os`, then `std.json.Pull` | 0.30 s | 32 MB, plus file pages the kernel can drop |
| `Fs.read`, then `std.json.Pull` | 0.47 s | 455 MB |

The whole generator (start clang, read, run the fact program, emit) takes 2.2 s on an idle machine and 7 s on a busy one. Clang takes over half of it. 15 writes 284 MB and 16 to 19 write 405 to 422 MB.

**Use the pull parser, not `std.json` values.** A tree of this file would need many times its size. `Pull.skip_value` passes over function bodies, which are most of it.

**One trap.** `std.sys.Process.run` captures at most 128 MiB (`std.sys.MAX_CAPTURE_BYTES` in `std/sys/process.blood`) and fails with an `IoError` beyond it (RAN: exactly 128 MiB succeeds, one byte more fails). Every major exceeds that. Send clang's output to a file with `Stream.File`, map it, and delete it after reading (RAN).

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
tool/bindgen/                 model + rules to pgsys, pgapi and C wrappers
  src/emit_sys.blood  src/emit_api.blood (07)  src/emit_c.blood  src/emit_index.blood
  src/verify.blood            witnesses and tests
  base/                       fixed parts: pgood.h, pgood.c, error.blood, base types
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

Pass 7 matters. About 100 declared functions per major are not in the server: compiler builtins, frontend functions, `_PG_init`. A wrapper for one would fail the final link. pgrx keeps a blocklist for some of these; a symbol check needs no upkeep.

### 3.3 Header discovery

pgrx keeps a list of about 500 `#include` lines per major. R13 asks for something that is not maintained by hand. RAN on all five majors:

1. Walk `includedir-server` (831 headers in 15, 910 in 19).
2. Skip by pattern: `fe_utils/`, `port/`, `jit/`, `extension/`, `snowball/`, Unicode data tables, Windows headers, `parser/gram.h`, the headers that PL/Perl, PL/Python and PL/Tcl install, `libpq/libpq-be-fe*.h` (for code that calls libpq), and `storage/checksum_impl.h`, which defines a function and so would define it again in the shims. 700 to 769 remain.
3. Leave out the fragments: lists meant for inclusion inside a macro, such as `parser/kwlist.h` and `tcop/cmdtaglist.h`.
4. Leave out the few that conflict with the rest: the regex library's private headers, `catalog/syscache_ids.h` (no include guard, already included by `utils/syscache.h`) and `postgres_fe.h`, which defines `FRONTEND`.
5. Compile the rest together: 694 to 755 headers, one compile, 0.2 s. If something they include is not installed, leave out what needs it (3.3.1). If two headers conflict, drop the later one. `report.txt` has clang's reason for each.

The patterns of 2 to 4 come from upstream's sources and are the same for every packager. What a particular machine lacks is found by step 5, never listed. `rules/headers.toml` holds the patterns.

Compiling every candidate alone gave the lists: one that fails is a fragment, or includes a header that is not installed (RAN, [`headers`](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/bindings/headers), 7 to 15 s per major). The tests over real bindings fail if step 5 drops a header, which is how a new one that belongs on a list shows.

This finds every header on pgrx's lists except `jit/jit.h` and `pg_config.h` (which `c.h` includes), and adds about 200 more.

A header that conflicts with the rest and is not on the lists fails PGOOD's tests, and on a user's machine is dropped with a warning. A new minor release must not stop people building.

**What is bound.** Declarations in the server's include directory, and the types that those refer to. A declaration in any other header, the system's included, is bound only if one of Postgres's needs it. For 18.6 on macOS that is 12 records, such as `sockaddr_storage`, `timeval` and `dirent`, and no function, global or constant (RAN).

#### 3.3.1 Headers that are not installed

A packaged server is built with other libraries, and some of its headers include theirs. Installing the server's headers does not install those. On Debian `libpq/libpq-be.h` cannot compile without a GSSAPI header, and takes `libpq/auth.h`, `Port` and `ClientAuthentication_hook` with it. An author who never touches that library should not need its headers.

The rule: a symbol that cannot be fully resolved is left out, with a warning, and nothing else is. PGOOD knows no library, header or type of one by name. `bindgen resolve` learns what is missing from clang, and repeats until clang accepts the headers:

1. **A header is not found.** Put an empty one in its place, last on the search path (`-idirafter`), so that a real one wins.
2. **A type name is unknown.** Declare it as a struct without a body. C can point at it, and refuses whatever needs its size.
3. **Clang refuses a declaration.** Take out the whole declaration. The types it declared are then unknown, so step 2 applies to them, and what needs them goes in turn.
4. **An `#if` asks about a macro that the missing header may define.** Take out the whole group, and the declaration around it. Clang would not complain, it would pick a branch.

Nobody's files change: an overlay (`-ivfsoverlay`) shows clang the edited text under the original path. The wrappers are compiled with the same overlay, so **C itself checks that no guessed layout is in use**. No size is ever made up.

A record that only holds a pointer to a missing type keeps its layout, so it is bound without that field. A dev build shows the gap as `left_out_N`.

| What is missing | What happens |
|---|---|
| a type, used through a pointer | the record stays, the field goes; a function or global that names the type goes |
| a type, used by value | the record goes, and what needs it by value or names it |
| a type in a function pointer or a typedef | the same as a pointer to it; a typedef of it is itself unresolved |
| a macro or enum constant used in a declaration, such as an array's length | the declaration goes |
| a macro in the body of a macro | that macro is not a constant, so it is not bound; not counted in the warning |
| an attribute macro after a struct's body | it reads as a variable, which `-Werror=missing-variable-declarations` refuses, so the record goes |
| a type used only inside an inline function | the function goes |
| headers that the missing one includes | they are never seen; one that Postgres also includes itself is found missing in its own round |
| a type that a later header does declare | the later declaration stands; what used the name earlier goes |

`-ferror-limit=0` shows all errors at once, so rounds grow with the depth of a chain, not with the number of errors. A missing header is fatal to clang, so each takes a round. 200 rounds are allowed, and running out is an error, not a partial result.

**Warnings.** One line per missing header, with a count and the remedy. Everything else is in `report.txt`:

```text
warning: gssapi/gssapi.h is not installed: 3 to 4 left out of the bindings. To get them, install that library's headers. The list is in report.txt.
```

If one header of Postgres includes several missing ones, nothing says which would have declared a name, so the count is a range. An author who uses a symbol that was left out gets Blood's `unbound_name` at that line, not the reason. `pgood` could look the name up in `report.txt` and add it; 06 does not plan that yet.

**Limits.** These would go unnoticed:

- a missing header that has an effect without a name, such as `#pragma pack`;
- a macro that starts with `_`. Those belong to compilers and are asked about everywhere, so `report.txt` notes the question and the answer is "not defined";
- a macro whose name Postgres also defines, or also asks about elsewhere.

`struct tag *` with a tag nobody declares is legal C, and stays an opaque pointer with or without the library.

[`missing_tests.blood`](../../tool/bindgen/src/missing_tests.blood) tests the rule with an invented library, absent and present. RAN once with the headers of GSSAPI, OpenSSL and ICU hidden from a server configured with all three ([`optional`](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/bindings/optional)): `Port` stays without its GSSAPI field, and `ClientAuthentication_hook` stays.

On Debian (RAN, all five majors) `gssapi/gssapi.h`, `gssapi/gssapi_ext.h` (from 16) and `sys/sdt.h` are missing. Left out are `pg_gssinfo`, `Port.gss`, `pg_GSS_error` and, from 16, `pg_store_delegated_credential`; and 114 macros and variables of the server's trace points, whose form depends on a macro that `sys/sdt.h` may define. No header is dropped. This adds about 4 s to a generation.

**Failure modes seen:**

| Problem | Response |
|---|---|
| Headers of a library the server was built with are not installed. | Leave out what needs them (3.3.1). |
| `pg_config --cppflags` names a macOS SDK that an update removed. | If the `-isysroot` path is missing, use `xcrun --show-sdk-path` and say so. |
| Server headers are absent (no `-dev` package). | Name the missing package for the platform. |

### 3.4 Reading the AST

- **File tracking is stateful.** Clang omits `loc.file` when it equals the previous one, so the reader must visit every location in document order, including those inside nodes it skips. `skip_value` alone is therefore not enough. Scan skipped values for `"file"`. Ignore the one inside `includedFrom`, which appears 762,764 times in 18.6 and does not change the current file (RAN).
- **Types are text** (`"bool (*)(struct Node *, void *)"`). `ctype.blood` is a small recursive-descent parser for C type names: base type, pointers, arrays, function types, qualifiers. Typedefs resolve through the typedef table. Records keep their names.
- **Unnamed records** are named `Parent__field`, for example `ExprEvalStep__d`. `typedef struct { .. } X` takes the name `X`.
- **The text for an unnamed type varies.** Clang writes `struct Outer::(unnamed at ..)` or `(anonymous at ..)` with or without the outer name. The parser accepts all of them, and matches the record by position, not by text.
- **Names can be hidden by macros.** `regex_t` is both a typedef and, after `regex/regex.h`, a macro. glibc does it to members: `si_pid` is a macro for `_sifields._kill.si_pid`. The fact program undefines a macro that hides the name of a record, or of a member of a system record.
- **`noreturn` moves.** It is part of the type's text in 15 to 17 and an attribute from 18.
- **Some types have no Blood form:** `__int128` and the SIMD vectors in `port/simd.h`. Functions that use them are reported, not bound.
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

1. `static inline void f_N(void) { (void)(M); }` fails for macros that are not expressions (37 to 41 per major).
2. `static const char s_N[] = "" M;` succeeds only for string literals.
3. `enum { e_N = _Generic((M), int: 1, unsigned: 1, ..) + 0*!!(M) };` succeeds only for integer constants.
4. `static const __typeof__(M) v_N = M;` succeeds for float and address constants.
5. What is left needs a zero-argument wrapper: `ProcArrayLock`, `InHotStandby`, `FirstNormalFullTransactionId`.

Four passes over 7,800 macros take 1.1 s on an idle machine (RAN, all five majors). `_Generic` matters in step 3: clang folds `!!"text"` to a constant, so without it every string passes for an integer (RAN).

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

- Record parameters arrive in C as `const T *` and are dereferenced there. 64 to 98 parameters per major.
- Record results (123 to 139 functions, over 100 of them `ObjectAddress`) go into a `static` in the wrapper, whose address is returned and read at once.
- `char` maps to `u8` everywhere. C's `char` is signed on macOS and x86-64 and unsigned on Linux arm64; one mapping keeps source portable. Wrappers take `uint8` and cast.
- `long` maps to `i64`, which is right for both supported platforms and wrong for Windows.

It is also much cheaper. In the planning prototype, a full check of the 18.6 package took 38 to 76 s and 3.4 GB with typed pointers on the wire, 11 s and 1.5 GB with `u64`, and 6.4 s and 1.4 GB with one service per header. The first two forms were rejected, so no probe repeats them.

## 5. Generated Blood

### 5.1 Services

R11 asks that the API not hide behind one catch-all service. Bindgen emits one `extern service` per header and one bundle:

```blood
pub extern service h_access_table {
    fn table_open(relationId: Oid, lockmode: i32, mut ret_: u64) -> u64 = "pgsys_table_open";
    fn table_close(relation: u64, lockmode: i32) -> u64 = "pgsys_table_close";
}
pub bundle Headers = { h_access_table, h_utils_lsyscache, .. }   // one per header that declares a function
pub bundle Raw = { std.Unsafe, pgood.Core, Headers, Globals }
```

A guarded operation returns the address of the caught `ErrorData`, or 0. `pgood.Core` is the short service over `pgood.c`: the current call and the slot (02 section 2).

- A wrapper names only its own header. An author can write `needs { std.Unsafe, pgsys.h_utils_lsyscache }` for a function that only does lookups, and `needs { pgsys.Raw }` when it does not matter. Both forms run in one extension on all five majors.
- **`Raw` can be needed but not provided.** `provide { pgsys.Raw }` is refused (`unsupported construct: provide`), because the bundle holds `std.Unsafe`. Glue writes `provide { std.Unsafe, pgood.Core, pgsys.Headers, pgsys.Globals }` instead (RAN).
- A function's service is its header in the **newest supported** major that has it, for `pgsys` and `pgapi` alike. The committed index supplies it, so a build for 15 knows where 19 put the function. 115 functions moved between headers across the five majors (RAN), and an author's `needs` row should not break because of that.

### 5.2 Functions

```blood
/// C: Relation table_open(Oid relationId, LOCKMODE lockmode)
/// access/table.h; 15 to 19
pub fn table_open(relationId: Oid, lockmode: i32) -> std.ffi.MutPtr<RelationData>
    needs { std.Unsafe, h_access_table } fails { pgood.Error } {
    let ret_: u64 = 0
    pgood.ok(h_access_table.table_open(relationId, lockmode, mut ret_))?
    std.ffi.MutPtr.from_raw(ret_)
}
```

The doc comment carries the C spelling, because Blood has no plain type aliases and `Relation` becomes `MutPtr<RelationData>`.

**This ran.** An extension over the full generated package opened `pg_class`, read `rd_refcnt` by both methods in 6.2, followed `rd_rel` to `relnatts`, read `work_mem`, received a null from `get_rel_name`, and turned `table_open(1)` into the original `XX000: could not open relation with OID 1` with its Postgres source location. The same author source runs on all five majors, dev and release ([`live`](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/bindings/live)).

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
- Postgres's `String` node is `pgsys.r#String`, because Blood refuses `String` in a signature with the hint that it is `str`; `r#String` works (RAN).
- Functions, constants and types share one namespace in Blood, unlike C. No collision appeared in any major. If one does, the type keeps the name and the other gets a trailing `_`, reported in the index.
- `test` blocks share it too: `test "cast"` collides with a function `cast` (RAN). Generated tests go in `pgsys.selftest`.

## 6. Types and values

### 6.1 Records

| C | Blood | Status |
|---|---|---|
| struct | `@derive(Copy) @repr(C) pub struct`, C field order | RAN |
| union | `@repr(C, union)`. A union literal requires members that are plain C data, which excludes records with zero-length arrays. | RAN |
| anonymous nested record | named `Parent__field` | RAN |
| unnamed member (19 only) | field `anonN`, plus field pointers that skip the level, so `p->x` stays one step | first part RAN: the four parents in 19 have C's layout |
| flexible array member | **left out of the struct**; a function returns its address | RAN |
| bitfields | bytes, plus getters and `with_` setters from C masks | RAN |
| fixed array | `[T; N]` | RAN |
| pointer to record | `std.ffi.MutPtr<T>`; `const` is dropped and noted in the doc | RAN |
| `void *` | `std.ffi.MutPtr<()>` | RAN |
| function pointer field | bare `std.ffi.CFn<fn(..) -> R>`, tested with `is_null()` | RAN |
| incomplete type | `@derive(Copy) @repr(C) pub struct X { priv opaque_: u8 }` | RAN |

Four rules came from failures, not from documentation:

1. **Opaque types must be `Copy`.** `MutPtr<T>` is `Copy` only if `T` is, so one opaque type otherwise makes every record that points to it unusable.
2. **Function pointers stay bare inside a record.** `Option<CFn<..>>` and `MutPtr<fn(..)>` fields can be read and written through a pointer, but C cannot return a record that has one: that fails to lower (`unsupported effects`). The bare form works everywhere.
3. **Zero-length arrays are kept out of records.** A union with one inside can be read but not built. Reading a struct by value loses the array's address anyway, so a pointer function is the right interface.
4. **`@align(N)` is needed** where C's alignment exceeds that of the remaining fields: a dropped flexible array of 8-byte elements, `PGAlignedXLogBlock`, `PGPROC` in 19. N comes from C.


Blood has no packed records, so one is bound as bytes of the right size, and the report says so. Postgres has none that needs it.

**The proof.** The generator writes `layout.h`, which `shims.c` includes, so bindings with a wrong layout do not compile. The error names the record and the field: `Mixed.after: Blood has this field elsewhere`. It uses the numbers that the rest of the package uses, and checks two things against them:

- **C's own record**, with `_Static_assert` on size, alignment and the offset of each field, flexible arrays included. A bitfield has no offset in C. So a function sets all of its bits and calls an undefined function marked `error` if others changed. The optimizer removes the call, or the compile fails.
- **The struct declared in Blood**, spelled in C with the same fields in the same order. This finds a wrong type, a missing field or wrong padding.

For 19 that is 1,663 records and 21,000 offsets. The time it adds to the 3 to 5 seconds that `shims.c` takes is within the noise.

**What is left.** Blood has `size_of` and `align_of` but nothing for an offset, and it evaluates a constant only when a program that uses it is built. So Blood itself asserts nothing. That it lays out `@repr(C)` as C does is trusted. It was compared once, in a server on macOS arm64: 8,545 to 9,546 fields per major, each read from Blood's copy of the record and at C's offset. All agree (RAN).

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
- `byte_add` traps on null (RAN). Plain addition would yield a small non-null address and a crash.
- In release builds, `r.read().rd_refcnt` compiled to one 4-byte load from offset 24 (RAN, disassembly), so the copy costs nothing. In dev builds the copy is real, and `RelationData` is several hundred bytes.
- About 10,300 of these functions exist for 18.6. `p.at(field)` with field constants was considered and rejected: it needs a new type and reads worse.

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
| needs code (`ProcArrayLock`) | zero-argument wrapper |

`pgsys.MAJOR` and `pgsys.VERSION_NUM` are generated constants. They cannot select code (PROBES.md P4); `@pg.only` does that.

### 6.4 Globals

`Globals` binds each with `@c_symbol`, and a wrapper returns the address, so `pgsys.work_mem().read()` works as the architecture shows. In release it is a load of the address and a load of the value (RAN).

- **`volatile` globals get C accessors instead** (21 in 18.6: `InterruptPending`, `CritSectionCount`, ..). Blood would emit an ordinary load that LLVM may move out of a loop (02 section 7.2). They return a value: `pgsys.InterruptPending()`.
- Array globals return a pointer to the first element.
- `Ffi.symbols` must list every name, since only a trailing `*` is allowed. A generated list of all 705 in 18.6 is accepted (RAN).

### 6.5 Nodes

18.6 has 479 node tags besides `T_Invalid`. 468 have a record; the rest are private to a `.c` file or share another's struct (`T_IntList`, `T_OidList`, `T_DistinctExpr`). Inheritance is by first field and at most two levels deep below `NodeTag` in every major (RAN). The bases are `Expr`, `Plan`, `PlanState`, `Path`, `Scan`, `ScanState`, `Join`, `JoinState`, `JoinPath`, `TupleTableSlot` and a few small ones.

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

## 7. C wrappers

### 7.1 Shape

[02 section 2.1](02-runtime-safety.md) has the shape and the macro. A wrapper delegates one call and holds no logic.

- Casts use C's own spelling from the AST, so clang checks every call against the real prototype.
- Compiled with the install's headers and preprocessor flags, `-O2 -ffunction-sections -fvisibility=hidden`.
- Only wrappers may use `-fvisibility=hidden`. In 15 `PG_MODULE_MAGIC` does not mark its function as exported, so glue compiled that way has no magic block (RAN). An export list at link time hides what glue should not show.
- All wrappers for all five majors compiled without an error, over the `pgood.h` and `pgood.c` of 02 (RAN).
- A function that can end the transaction needs no special wrapper, since no guard restores a resource owner. The rules still name those functions, because they invalidate anchors (07). The call graph of 7.2 finds 180 bound functions in 18.6 from which one can be reached (RAN), an upper bound that nobody has reviewed.

**Cost for 18.6 (RAN):** 1.3 MB of C, about 4 s in one file at `-O2`, a 5 MB object. Linked into the test extension with `-dead_strip`, only the 5 wrappers it uses remain of 7,925, and the library is 74 KB in release and 79 KB in dev. So compile them once per install, one object per header in `libpgsys_shims.a`, and let the linker discard the rest. On Linux `--gc-sections` leaves the same 5, and the library is 93 KB in release and 108 KB in dev. The one-file compile takes 13 s there (RAN).

### 7.2 Which functions need no guard

Each function's rule may set `wrapper = "nothrow"`; without one it is guarded (07 section 3.2). A rule is data with a reason and evidence, not code.

**A tool checks them.** [`nothrow`](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/bindings/nothrow) disassembles each server, builds the call graph and asks whether a function can reach `errstart`, `errfinish`, `pg_re_throw`, `siglongjmp` or an indirect call. RAN:

| | 15.19 | 16.15 | 17.11 | 18.6 | 19rc1 |
|---|---|---|---|---|---|
| Extern functions examined | 6,527 | 6,757 | 6,950 | 7,199 | 7,314 |
| **Provably cannot throw** | 806 | 825 | 800 | 841 | 829 |
| Cannot throw directly, but reach an indirect call | 652 | 668 | 1,125 | 1,181 | 1,196 |

- Only about one function in nine is provably safe. Guarding by default is right.
- Intuition is unreliable. `bms_is_member`, `pg_mblen` and `RelationClose` look harmless, and the audit could prove none of them safe: each reaches a throw or an indirect call.
- The proof covers one build. `BufferGetBlockNumber` is proved on a release server and not on an assert build, where its `Assert` calls other functions (RAN). And inline functions need the same check on the compiled wrappers. So the tool **vetoes and suggests**; a person adds the entry, with a reason. An entry the tool cannot prove needs a stated argument and a second reviewer.
- A stripped server works too. Its local functions have no names, so their calls count for the exported function before them: less is proved, and what is proved holds. The PGDG servers give 783, 809, 858, 923 and 911 functions of 6,580 to 7,361 (RAN).
- A wrong entry that both miss lets Postgres jump over Blood. Nothing catches that at run time.
- `tool/analyze` will work from source instead (07 section 4). Clang over the whole 18.6 backend gave the same kind of graph in 16 s (F9), and source also shows null returns, allocation and assertions, which a disassembly does not.

`palloc` and `MemoryContextSwitchTo` show both ends. `palloc` stays guarded, since it can fail. `MemoryContextSwitchTo` is an inline assignment and goes on the list.

**Omitted entirely:** `errstart` and its family, functions using `va_list`, frontend entry points and `*Main` functions. Other `noreturn` functions, such as `proc_exit`, keep a guarded wrapper whose Blood return type is `()`.

**Variadic functions** are 21 to 31 per major, mostly `errmsg` and `printf` variants. `appendStringInfo` and `psprintf` are left out: a Blood string goes in through `appendBinaryStringInfo`.

### 7.3 Function-like macros

pgrx-c-macros translates C macros into Rust. It is about 48,000 lines and refuses what it cannot prove. We do not need it. Every Postgres call already goes through C, so a macro becomes a wrapper and clang interprets it:

```c
ErrorData *pgsys_PageGetItemId(uint64 a0, uint32 a1, uint64 *ret) { PGOOD_WRAP(*ret = (uint64) PageGetItemId((Page) a0, a1)); }
```

The one missing fact is parameter types. Sources, in order:

1. **Borrow them from a newer major.** 283 of 15's function-like macros are functions in a later one, including the whole `VARATT` family and `TupleDescAttr`; 102 of 16's, 101 of 17's, 41 of 18's (RAN). The signature comes from the committed index, and this gives the author one name across majors.
2. **`rules/macros.toml`**, for the rest worth having: `ItemIdGetOffset = "unsigned (ItemId itemId)"`. If clang rejects the wrapper, the entry is wrong: the wrapper holds the result in the type the rule gives, so C checks that too. Our tests require each entry to compile on every major where the macro exists.
3. **The author's own**, in `pgood.toml` under `[bindings] macros`, in the same form.

Thirteen common macros and macro-like calls, including `VARSIZE_ANY`, `GETSTRUCT`, `heap_getattr` and `PG_GETARG_TEXT_PP`, compiled this way from one source on all five majors (RAN). `__auto_type v = (0, MACRO(..))` finds the result type; the comma is needed because a bitfield cannot initialize `__auto_type` directly.

Not bound: 104 statement macros such as `PG_TRY` and `foreach`, and those that paste tokens. The index lists each unbound macro with a reason.

**Cost.** A call per `ItemIdGetOffset` is acceptable for raw code. Tight loops over varlena headers or page items should use a batched wrapper (02) or a field read. If profiles show a need, a macro can be written in Blood in `pgood` and tested against its wrapper. 03 does this for varlena headers.

### 7.4 Calling and supplying function pointers

- **Calling one** (a hook's previous value, `amroutine->ambuild`) can throw, so it needs a guard. Bindgen emits `pgsys.call.<typedef>(f, args)`, a guarded wrapper per function-pointer type. 18.6 has 367 distinct types among record fields. A null pointer returns an error, not a crash.
- **Supplying one** is 04 and 05's: glue generates a C entry point and hands its address over as a `CFn`. Bindgen gives them the C types (section 11).
- **SQL-callable builtins** (`int4pl` and about 2,960 others) need no wrapper each. A `Builtins` service returns their addresses through `@c_symbol`, for use with `pgsys.DirectFunctionCall2Coll`. ASSUMED (BINDINGS-P5).

## 8. Cost to an extension

The question was whether complete bindings are affordable or must be pruned. For the full 18.6 package (7,925 wrappers, 10,313 field functions, 1,629 records, 10,481 constants, 705 globals), RAN:

| | Time | Memory | Store |
|---|---|---|---|
| `blood check ext`, cold | 0.7 s | 538 MB | |
| `blood build ext --emit staticlib --dev`, cold | 1.1 s | 504 MB | 122 MB |
| The same in release, cold | 1.1 s | 512 MB | 122 MB |
| Either after an edit to the extension | 0.2 s | 195 MB | |
| `blood check` of **all of `pgsys`**, cold | 6 to 17 s, by load | 1.2 to 1.3 GB | 200 to 215 MB |

**Blood checks only what is reached.** So bind everything, and never check the whole workspace on a user's machine. `pgood check` must name the author's package and glue. Checking all of `pgsys` belongs in PGOOD's own tests. The same holds with `pgapi` on top: 484 services and 7,365 operations over the real 18.6 signatures check in 2.3 to 2.8 s, and an extension that uses one of them builds in 1.4 s cold and 0.25 s after an edit (F8, RAN).

One caution: a single generated `test` with 1,500 checks crashes the compiler with a stack overflow, on every major (RAN). Generated functions are limited to 40 statements.

## 9. Where output lives

| Option | For | Against | Verdict |
|---|---|---|---|
| Commit generated bindings per major and ship them | Reviewable; no generator on the user's machine; same everywhere | **Wrong layouts** for some builds (1.2). About 6.5 MB per major per platform in the repository. Tied to the minor release and options we happened to use. | Rejected |
| Ship them and refuse on a mismatch | Safe | Refuses assert builds, which are the normal development server | Rejected |
| Commit names and signatures per major, ship layout facts for common builds, regenerate only the facts on a mismatch | Most of the output is reviewable; clang alone is needed on a mismatch | R15 rules out shipping. Two paths to the same output, and the rarely used one breaks first. Signatures vary by build too (`AssertTransactionIdInAllowableRange` exists only with assertions). | Rejected |
| **Generate per install, commit an index** | Always matches the server; author headers and macros work the same way; no layout drift | The generator must work on users' machines | **Chosen** |

The generator needs only clang, which Blood needs already. Expect a few seconds, mostly compiling wrappers, once per install.

```text
<pgood home>/bindings/<fingerprint>/
  pgsys/package.blood
  pgsys/src/<header path>.blood      one file per header: types, constants, functions
  pgsys/src/{services,globals,oid,nodes,call,selftest}.blood
  c/<header path>.c                  wrappers
  c/pgood.h  c/pgood.c               fixed
  pgapi/                             package.blood and one file per header (07)
  libpgsys_shims.a
  model.json                         for 04 and 05
  report.txt                         everything not bound, and why
```

In the repository, `runtime/c` holds `pgood.h` and `pgood.c`, `runtime/pgood` the Blood side of errors, `tool/bindgen/base` the base types, and `rules/api/pg15.txt` to `pg19.txt` the index.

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

A change regenerates everything, since extraction takes 2 to 7 s. Then only files whose bytes differ are written and only their wrappers recompiled. One Blood file per header keeps a change local, and Blood's own store handles the rest.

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
| `layout.h`: size, alignment, every offset and every bitfield, of C's record and of the struct declared in Blood (6.1) | whenever the wrappers compile | errors in the generator, stale bindings, wrong flags. RAN, all majors |
| **Type witnesses**: for each function, `_Static_assert(__builtin_types_compatible_p(__typeof__(&table_open), Relation (*)(Oid, LOCKMODE)))`, with the right side printed from **our** type tree | every generation | errors in the type parser, changes in clang's JSON |
| The same for every field | every generation | same |
| Full `blood check` of `pgsys` | `tool/bindgen/tests`, all majors | anything unreached by examples. RAN. |
| Live test: fields, a null, an error, globals, records by value, bitfields, nodes | `tool/bindgen/tests`, every major, dev and release | wire errors. RAN. |
| Nothrow audit (7.2) | our tests, every major | bad policy entries |
| Every kind of declaration, in a few lines of C, against the text it should become | `blood test` in `tool/` | mistakes in the generator. RAN. |
| An invented library's headers, absent and present (3.3.1) | `blood test` in `tool/` | a guessed layout in use; too much or too little left out |
| Two generations are byte-identical | `blood test` in `tool/` | nondeterminism. RAN. |

The witness check is the answer to an unstable JSON schema: the parser's result is proved against the compiler by a route that does not use the JSON.

## 11. The model file

04 and 05 must not parse headers. `model.json` holds, for one install:

- every function-pointer typedef and hook variable with C and Blood parameter types (29, 30, 30, 33 and 37 hook variables in the five majors' server headers)
- every record with function-pointer fields, in member order, marking which are optional where the rules say so: `IndexAmRoutine`, `TableAmRoutine`, `FdwRoutine`, `TsmRoutine`, `CustomScanMethods`, `OutputPluginCallbacks` and the rest
- syscache identifiers and catalog struct columns
- node tags with struct and base
- wrapper class of every function
- `DLSUFFIX`, which is `.so` in 15 and `.dylib` from 16 on macOS (RAN: 15 would not load a `.dylib` by base name)

C does not say whether a callback is required. For 05's "missing required member" error, that fact comes from the rules (07 section 3.4).

## 12. Platforms

| | macOS arm64 | Linux |
|---|---|---|
| Status | RAN | RAN on x86-64 and arm64 with PGDG's packages |
| `char` | signed | unsigned on arm64; both map to `u8` |
| Reading exports | Mach-O | ELF `.dynsym` |
| Discarding wrappers | `-dead_strip` | `--gc-sections` |
| Undefined symbols | linker, with `-bundle_loader` | the tool, from pass 7's set |
| Server built with GCC | no | yes. The generator takes `--cppflags` only and ignores `--cflags` (RAN) |
| Missing library headers | none | `gssapi/gssapi.h`, `sys/sdt.h` (3.3.1) |

`pkg/binfmt` has ELF and Mach-O readers (VERIFIED present; use for symbol tables ASSUMED). `nm` is the fallback, and comes with the compilers.

The generator binds the host only. Cross-compilation would need the fact programs to run elsewhere; reading constants from the object file instead would remove that limit, but nothing requires it now.

## 13. Probes

Done, on macOS arm64 and Linux x86-64, and deleted. What could break by a mistake of ours is now tested in `tool/bindgen` (section 10); the rest are findings, recorded in the sections named. The links in those sections go to the last commit that had the programs.

| Probe | Shows | Sections |
|---|---|---|
| `extract` | A Blood program runs clang and reads 422 MB of JSON; the counts; macro classification; repeatable output | 1, 2, 3.4, 3.5 |
| `headers` | Discovery, the exception lists, dropping what conflicts | 3.3 |
| `optional` | Headers of libraries that are missing: the same bindings, less what needs them | 3.3.1 |
| `majors` | Differences between majors; macros that become functions | 1.1, 5.1, 7.3 |
| `variants` | Layouts and functions depend on build options | 1.2 |
| `crossing` | Nulls, records and `char` between Blood and C | 4 |
| `language` | Each Blood rule that shapes generated code, with the form that fails and the form that works | 5.4, 6 |
| `layout` | Size and alignment of every record; a full check of `pgsys` | 6.1, 8 |
| `live` | One extension source over complete bindings, dev and release; node casts, bitfields, dropped wrappers, costs | 5 to 8, 11 |
| `macro-shims` | Thirteen macros as wrappers | 7.3 |
| `nothrow` | The call-graph audit | 7.2 |

Open:

| ID | Question | Smallest program | Expected | If not |
|---|---|---|---|---|
| BINDINGS-P1 | Does all of this hold on Linux arm64? **Yes**, as on x86-64 (RAN, `tool/linux/run`) | The generator and live test with distribution packages | same results | per-platform fixes in passes 1 and 7; `nm`; one wrapper object per function |
| BINDINGS-P2 | Is the JSON usable from clang 16 to the newest release? | Pass 3 and the witnesses under each version | witnesses pass | per-version readers, or the parser over `clang -E` |
| BINDINGS-P3 | Do type witnesses hold for all functions and fields? | Generate them for five majors | no failures | list exceptions; each is a parser bug or a documented C quirk |
| BINDINGS-P5 | Can one service hold about 3,000 `@c_symbol` functions? | `Builtins` for 18.6; call `int4pl` | builds; unreached names not linked | C table from name to address |
| BINDINGS-P6 | Do guarded function-pointer callers work? | Call a saved `planner_hook` and one that throws | value or `fails` | hand-written callers for hooks only |
| BINDINGS-P7 | Does the generator handle flags from GCC-built servers? | `pg_config` from Debian's own, Ubuntu's and RPM packages (PGDG on Debian: yes, RAN) | parses with filtered flags | per-flag denylist |
| BINDINGS-P9 | Is the C type parser fast and complete in Blood? | `ctype.blood` over all type strings of five majors | under 0.5 s, no failures | cache by string |

## 14. Work items

| ID | Work | Depends on | Accepted when |
|---|---|---|---|
| BINDINGS-W1 | Tests of the generator, in place of the probes | none | `blood test` in `tool/` and `pgood test` in `tool/bindgen/tests` pass on five majors. **Done** on macOS arm64 and Linux x86-64. |
| BINDINGS-W2 | `install`, `headers`, `clang`, `ast`, `ctype` | none | all declarations of five majors parsed; P2, P3, P9 closed |
| BINDINGS-W3 | `macros`, `facts` | W2 | classification counts match section 1 or the difference is explained |
| BINDINGS-W4 | `model`, export check, `model.json` | W2, W3 | holds every item section 11 lists, for five majors |
| BINDINGS-W5 | Emit types, constants, fields, globals | W4 | `layout.h` compiles on five majors. Done |
| BINDINGS-W6 | Emit services, Blood functions, C wrappers | W4, RUNTIME-W3 | live test passes on five majors; no unguarded function outside the policy |
| BINDINGS-W7 | Nodes and casting | W5 | every tag with a struct casts; shared tags compare |
| BINDINGS-W8 | Nothrow audit of the compiled server and wrappers | W6, RULES-W3 | a test rejects a deliberately wrong nothrow rule |
| BINDINGS-W9 | Macro wrappers: borrowed, policy, author-supplied | W6, W10 | the `VARATT` family has one signature on all five majors |
| BINDINGS-W10 | API index and its diff | W4 | adding a minor release yields a reviewable diff |
| BINDINGS-W11 | Cache, fingerprint, `[bindings]` | W6, TOOLING-6 | changing one header recompiles only its wrappers; switching between assert and release servers never mixes bindings |
| BINDINGS-W12 | Function-pointer callers, `Builtins` | W6 | P5, P6 closed |
| BINDINGS-W13 | Linux | W6 | P1, P7 closed on both architectures. x86-64 with PGDG packages passes by hand |
| BINDINGS-W14 | What is not bound, and why | W10 | `pgood show NAME` knows every name of the headers: it prints the C definition, the reason, and what takes its place (`rules/instead.txt`). **Done** |

## 15. Conflicts, settled

| # | Was | Settled as |
|---|---|---|
| X1 | 00 and 06 shipped bindings for every major | Generated per install (R15). 00 sections 2 and 7 and 06 sections 6 and 12 follow this spec. |
| X2 | 00 put every bound function in one `Shim` service | There is no such service. Functions go in per-header services, gathered in `Headers` and `Raw`; `pgood.Core` holds the few names of `pgood.c`. |
| X3 | `pgood check` checked a whole workspace | It names the author's package and glue. |
| X4 | Some specs passed typed pointers | Section 4 is a rule for every wrapper: addresses cross as `u64`. |
| X5 | 05 named a C typedef as a Blood type | Glue writes out the `CFn<fn(..)>` type from the model. |

### Needed from others

| Spec | Need |
|---|---|
| 02 | The fixed `pgood.h` and `pgood.c` (RUNTIME-W3) |
| 03 | The varlena operations it wants batched; typed lists |
| 04 | Its use of `model.json`; `Ffi.symbols` in glue must list exported bodies, because an `@export` name not listed there is refused (RAN) |
| 07 | Rules for every item; required members of each callback table |
| 06 | Cache location, `[bindings]` in `pgood.toml`, link flags, version-gate messages built on the index |

## 16. Risks

| Risk | Response |
|---|---|
| Clang changes its JSON | Witnesses fail loudly; tests with several versions; the `clang -E` parser as fallback |
| A Postgres minor breaks generation for users | A conflicting header is dropped with a warning; minors are tested as they appear |
| Raw enums let authors mix them up | Documented; `pgood` uses real enums |
| `MutPtr` drops `const` | Documented; writing through one is already raw code |
| Blood changes how records or nulls cross | Section 4 is a conformance probe, and the wire uses only scalars |
| Someone reads a large struct in a dev-build loop | Field pointers; noted in the raw-access guide |
