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
