# Probe results

What we have compiled and run, as opposed to read in source. Toolchain: Blood 0.0.19 on macOS arm64 (Apple clang 17). Postgres 15.19, 16.15, 17.11, 18.6 and 19rc1. **Linux has not been tested.**

## P1. Errors, traps and globals across the boundary: works

Source: [`probes/boundary`](../../probes/boundary/). Identical output on all five Postgres versions, in dev and release builds.

- Blood reads Postgres data globals (`work_mem`, `CurrentMemoryContext`) through `@c_symbol` and `std.Unsafe`.
- A Postgres `ERROR` caught in a C shim travels through Blood as a `fails` value, runs `defer`, and is rethrown from an outer C wrapper after Blood has returned. The original SQLSTATE and source location survive.
- A Blood trap becomes an ordinary `ERROR` that includes the Blood file and line. The backend survives. **`defer` does not run.**
- 300,000 caught errors: no growth in backend memory. 300,000 traps, each with one live 3-element `Vec<i32>`: about 9.7 MB of growth, or roughly 32 bytes each. **A trap leaks what the frame owned.**
- Rough call cost, 5 million calls of `add`: 895 ms through two wrappers and one `PG_TRY`, against 722 ms for the built-in `int4pl`. One run on a laptop, not a benchmark.

## P2. Link model: `staticlib` plus our own final link

- `blood build --emit staticlib`, then linking the archive with C objects using `clang -bundle -bundle_loader <postgres>`, works. Host symbols are resolved strictly at link time.
- `blood build --emit cdylib` fails with undefined host symbols when given no extra linker flags.
- The outermost symbol Postgres calls must be C. If a Blood `@export` were outermost, the final rethrow would `longjmp` over a live Blood frame.
- Without an export list, the library also exposes `blood_*` hooks and internal wrapper symbols. The final link must hide them.

## P3. A derive cannot produce an exported function: source reading, conclusive

`std.meta.Item.Fn` in Blood's `std/meta.blood` has fields for name, parameters, return type, needs, overflow and body, and none for attributes. Neither does `DerivePlan.Define`. A derived function therefore cannot carry `@export`, so derives alone cannot replace `#[pg_extern]`; a source generator must write the exports. Derives can still see a function's parameters, types, attributes and docs.

## P4. Selecting code by Postgres version: not in the language

- Blood has `@target(os: ...)` and no user-defined flags, features or defines.
- `if PG_MAJOR >= 17 { only_in_17() }` with a constant condition is rejected with `unbound_name`: the dead branch is still checked.
- An unknown attribute such as `@pg(min: 17)` is rejected, so version-annotated source cannot go to the compiler unprocessed.
- **File selection works.** Listing `src/compat_pg17.blood` in the manifest's `unloaded` removes it, so two files can define the same function for different versions. Paths are relative to the package root. Loading both is a `duplicate_definition` error.

So version selection has to happen before the compiler runs: by choosing files, by generating a source tree per version, or by both.

## P5. The Postgres surface is large but regular

Counted with regular expressions over the installed server headers (`port`, `common`, `lib`, `libpq`, `snowball` and `fe_utils` excluded), so the figures are approximate.

| | 15.19 | 16.15 | 17.11 | 18.6 | 19rc1 |
|---|---|---|---|---|---|
| Functions declared | 9,241 | 9,485 | 9,640 | 9,963 | 10,122 |
| Headers declaring them | 458 | 463 | 471 | 485 | 492 |
| Hook types and access method or FDW callbacks | 138 | 138 | 139 | 144 | 149 |

- 8,748 functions exist in all five majors, and 7,765 of those (89%) have the same declaration in each. 96 moved to another header at least once.
- Each new major changed the declarations of 145 to 432 functions. 19 also changed 30 callback or hook types.
- About 2,950 of the 18.6 functions are SQL-callable entry points from `utils/fmgrprotos.h`.
- **One generated service per header is feasible for the type checker.** A synthetic package with 485 services and 9,963 operations, each converting an error code to a `fails` value, passed `blood check` in 4 to 6 seconds using about 380 MB. The signatures were uniform and simple.
- **Unused operations cost nothing in the finished library.** An extension using 2 of the 9,963 operations linked to about 53 KB, and only the 2 matching C functions survived `-dead_strip`, in dev and release builds.
- **Unused operations do cost build time.** After a trivial edit to the file holding all of it, a release build took 5.1 seconds and 1.1 GB of memory. Whether an unchanged `pgapi` package is cached when only the author's package changes was not tested, and real signatures and structs will be heavier.

## P6. Bindings depend on how Postgres was built

- Postgres 18.6 headers with `USE_ASSERT_CHECKING` on and off give different layouts for 3 of the 1,495 structs compared: `MemoryChunk`, `MemoryContextMethods` and `JumbleState`. Some functions, such as `AssertTransactionIdInAllowableRange`, are declared only with it on. Other flags and platforms change more.
- Apple clang 17 parsed about 670 server headers together in 0.17 seconds. Writing its JSON syntax tree, 197 MB, took 1.7 seconds. Reading that tree and generating code come on top.
