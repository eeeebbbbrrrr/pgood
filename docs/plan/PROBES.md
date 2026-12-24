# Probe results

A probe is a temporary program: this file and the specs keep what it showed, and the program is deleted. Links to deleted ones go to the last commit that had them.

What we have compiled and run, as opposed to read in source. P1 to P6 came before the specs, F1 to F10 check fixes made after the review, and the last sections collect what each spec ran. [PLAN.md](PLAN.md) lists the probes still open. Toolchain: Blood 0.0.19 on macOS arm64 (Apple clang 17); everything in `probes/` has since run on [the commit that PGOOD needs](../../tool/blood/README.md). Postgres 15.19, 16.15, 17.11, 18.6 and 19rc1. P7 and P8 ran on Linux from the start; the finished suites have since run on Linux x86-64 too.

## P1. Errors, traps and globals across the boundary: works

Source: [`probes/boundary`](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/boundary). Identical output on all five Postgres versions, in dev and release builds.

- Blood reads Postgres data globals (`work_mem`, `CurrentMemoryContext`) through `@c_symbol` and `std.Unsafe`.
- A Postgres `ERROR` caught in a C wrapper travels through Blood as a `fails` value, runs `defer`, and is raised again by the C entry point after Blood has returned. The original SQLSTATE and source location survive.
- A Blood trap becomes an ordinary `ERROR` that includes the Blood file and line. The backend survives. **`defer` does not run.**
- 300,000 caught errors: no growth in backend memory. 300,000 traps, each with one live 3-element `Vec<i32>`: about 9.7 MB of growth, or roughly 32 bytes each. **A trap leaks what the frame owned.**
- Rough call cost, 5 million calls of `add`: 895 ms, against 722 ms for the built-in `int4pl`. That was one run of an older, hand-written boundary. 02 section 11 has the current costs.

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
- **Unused operations do cost build time.** After a trivial edit to the file holding all of it, a release build took 5.1 seconds and 1.1 GB of memory. F8 repeats this with real signatures and a separate package.

## P6. Bindings depend on how Postgres was built

- Postgres 18.6 headers with `USE_ASSERT_CHECKING` on and off give different layouts for 3 of the 1,495 structs compared: `MemoryChunk`, `MemoryContextMethods` and `JumbleState`. Some functions, such as `AssertTransactionIdInAllowableRange`, are declared only with it on. Other flags and platforms change more.
- Apple clang 17 parsed about 670 server headers together in 0.17 seconds. Writing its JSON syntax tree, 197 MB, took 1.7 seconds. Reading that tree and generating code come on top.

## P7. The boundary on Linux, arm64 and x86-64: works

Source: [`probes/boundary`](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/boundary). Debian 13, clang 19, glibc 2.41, in containers: arm64 in a VM, x86-64 on a Zen 2 desktop. Postgres 15.20, 16.16, 17.12 and 18.7 from the PGDG packages, which are release builds.

- **P1's checks pass on all four majors, dev and release,** with identical output on both architectures and on macOS: errors keep their SQLSTATE and location, `defer` runs, a trap becomes an `ERROR`, the backend survives, and 20,000 of each in a loop cause no crash.
- **A version script hides everything else** (arm64). Only the magic function, the SQL functions and their `pg_finfo_*` symbols are exported. GNU ld and lld both do it. Without one, 19 symbols are exported.
- **A missing symbol links silently.** The tool has to check undefined symbols itself, as 06 section 6.4 plans.
- Not tested here: 19, thread-local state after `fork`, dropping unused wrappers at full size, and every other probe in this file.

**The compiler and the output have separate CPU requirements on x86-64.** The Blood 0.0.19 compiler itself needs an x86-64-v3 CPU and refused to start under QEMU, which offered v2. Its output uses AVX2 by default: 432 instructions in this small library mention a `ymm` register. With `BLOOD_CPU=generic` there were none.

## P8. Where contrib `hstore` can be beaten

Postgres 17.12 on the machine of P7, one run each. The numbers and what they stand for are in [08, section 1](08-bloodstore.md#1-where-hstore-can-be-beaten).

- Reading one key from 970 kB values: 60 ms for 200 rows, against 5 ms to fetch only the slices needed.
- `@>` on two keys that share values: hstore's GIN index returned twice the matching rows. An index on `key=value` returned exactly the right ones.

## F1 to F6, F10. Fixes for the review's findings: work

They first ran as a hand-written C extension, now removed. The last column says where each runs today, in Blood over generated C and with a control.

| ID | Question | Result | Now in |
|---|---|---|---|
| F1 | Does the original error survive a `finally` body that fails? | Yes. The first error waits, and a later one does not replace it (02 section 2.4). | `runtime/hooks` |
| F2 | Can a log hook run without touching the message in flight? | Yes, with a fixed buffer and no guarded call. | `runtime/hooks` |
| F3 | Can a loop of recovered errors be canceled? | Yes (02 section 5.2). Control: the cancel was swallowed. | `runtime/cancel` |
| F4 | Is a session usable after commit and a trap in a procedure? | Yes. | `runtime/subtransactions` |
| F5 | Does a generation detect a dead kept value? | Dropped: it was a run-time check. Types refuse the wrong uses instead (02 section 6.6). | [`api`](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/runtime/api), checked only |
| F6 | Does `InterruptHoldoffCount` see page locks and LWLocks? | It did, on every major. The design no longer asks. | removed |
| F10 | Does a nesting counter survive errors? | Yes, with `defer`. A plain counter was 3 too high after three nested failures. | `runtime/hooks` |

## F7. The shape of generated `pgapi`: works in miniature

Source: [`probes/pgapi-shape`](https://github.com/eeeebbbbrrrr/pgood/tree/0493fb3abe7b674d8828195c834abd7abfedaf26/probes/pgapi-shape), with C stubs in place of Postgres, and [`probes/pgapi-names`](https://github.com/eeeebbbbrrrr/pgood/tree/0493fb3abe7b674d8828195c834abd7abfedaf26/probes/pgapi-names).

- One service per header, a `linear` handle with its release function, borrowed references, a nullable result, a hook argument and a single-use `Prev` compile, link and run, dev and release.
- Eight wrong programs are refused, each with the expected code ([07, section 6](07-rules-and-pgapi.md)).
- In the release build, calls through layers became direct calls to the C stubs.
- C names work as they are: `pgapi.planner` as a type, `pgapi.Query.commandType(q)` as an accessor, `Places.IterateForeignScan` as a companion.
- A package without `ffi` may not hold `std.Unsafe` in its layers, so `pgood` and `pgapi` both declare it.

## F8. `pgapi` at full size: fast enough

Generated by a throwaway script from the real signatures of 18.6: 484 services, 7,365 operations, 2.9 MB of source. Struct accessors, callback tables and wrappers were not included.

| | |
|---|---|
| `blood check` of `pgapi` | 2.3 to 2.8 s, about 975 MB |
| Extension using one operation, release build | 1.4 s cold, 0.10 s unchanged, 0.25 s after an edit |
| Store | 127 MB |
| Wrapper symbols left in the result | 1 |

An unchanged `pgapi` is cached when only the extension changes.

## F9. Analyzing Postgres source with clang: practical

Source: [`tool/analyze`](../../tool/analyze/), written in Blood, with [`probes/rules`](https://github.com/eeeebbbbrrrr/pgood/tree/598b238597a49131d28935ab705170858d65c6af/probes/rules). It reads a built source tree and says for each function whether it can raise an error, and why.

| | 15.19 | 16.15 | 17.11 | 18.6 | 19rc1 |
|---|---|---|---|---|---|
| Functions | 17,370 | 18,537 | 19,398 | 20,271 | 21,027 |
| Can raise an error | 13,126 | 14,091 | 13,658 | 14,160 | 14,667 |
| Only through a function pointer; counts as "can" | 674 | 629 | 1,669 | 1,764 | 1,783 |
| Cannot | 3,570 | 3,817 | 4,071 | 4,347 | 4,577 |

A run takes 13 to 45 seconds. Every function the five servers export has an answer, and a throw planted in a copy of 19rc1 was found and changed 32 answers. `bms_is_member` and `LWLockRelease` can raise an error; `MemoryContextSwitchTo` and `list_member_ptr` cannot.

**The first version was wrong.** It called 241 functions safe that are not, `appendStringInfo` among them, because it skipped `src/port` and `src/common` and took an unseen function for harmless. Unknown now counts as "can". "Cannot" still holds only for the build and platform analyzed. The analyzer has not run on Linux.

## V1 to V7. Failures the review reproduced

The programs were C extensions on 15.19 and 18.6; [90-review.md, section 5](90-review.md#5-probes-from-this-review) has the table. V1 to V4 led to F1, F2, F5 and F4. V5 (a read-only query cannot see its own function's insert), V6 (two libraries cannot define one setting) and V7 (a parallel worker can load a newer library than its leader) are facts about Postgres that the design now works with.

## Results from the specs

Each spec has the details. "Kept" means that the program was in [`probes/`](https://github.com/eeeebbbbrrrr/pgood/tree/0493fb3abe7b674d8828195c834abd7abfedaf26/probes), which is deleted: what is worth checking again is a test now.

| Area | What ran | Majors | Program |
|---|---|---|---|
| Four-package workspace, layers over `std.Unsafe`, borrowed text, nested SPI, errors that wait (00: A1, A3) | works; 20,000 caught errors left no stray contexts | 15 to 19, macOS and Linux x86-64 | [`probes/workspace`](https://github.com/eeeebbbbrrrr/pgood/tree/0493fb3abe7b674d8828195c834abd7abfedaf26/probes/workspace) |
| `std.Unsafe` grants, two libraries in one backend, traps in callbacks, context lifetimes, projection of the example, `caps: []` (00: A2, A4 to A9, A13, A15, A16) | works, apart from two holes in Blood's ownership checker (below) | 15 to 19 where a server is involved, macOS and Linux x86-64 | [`probes/arch`](https://github.com/eeeebbbbrrrr/pgood/tree/0493fb3abe7b674d8828195c834abd7abfedaf26/probes/arch) |
| Binding generator in Blood, with 7,000 or so C wrappers: layouts match C, a test extension runs, what depends on a library that is not installed is left out, with no list of libraries (01) | works; now tested in `tool/bindgen` | 15 to 19, macOS and Linux x86-64 | [`probes/bindings`](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/bindings) |
| Callbacks as the analyzer writes them, joined with generated bindings and C, in real servers: two chained hooks with another extension inside and around them, the callback of an index build, an index access method; an error, a trap and a Postgres error in each, and one callback that may not raise (05: API-23; 07: RULES-W6, W7) | works; the types for results and some arguments still need changes | 15 to 19, macOS and Linux x86-64 | [`probes/bindings/callbacks`](https://github.com/eeeebbbbrrrr/pgood/tree/598b238597a49131d28935ab705170858d65c6af/probes/bindings/callbacks) |
| Misusing Postgres functions: four misuses in C that do damage, each beside the correct use, and type checks that refuse such code or show that no type can (07, RULES-P7) | works | 15 to 19, macOS and Linux x86-64 | [`probes/rules/misuse`](https://github.com/eeeebbbbrrrr/pgood/tree/0493fb3abe7b674d8828195c834abd7abfedaf26/probes/rules/misuse) |
| Errors, `fork` after preload, errors while saving an error, nested subtransactions, cancel, traps, stack limit, `malloc` failure (02, section 13) | works; found seven mistakes in 02, now fixed (its table C7 to C13) | 15 to 19, macOS and Linux x86-64 | [`probes/runtime`](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/runtime); our own code: [`runtime/tests`](../../runtime/tests/) |
| A model of how errors, cancels and traps cross, tried in every state with Blood's `verify`, and the real code compared with it step by step (00: AR-12; 02, section 2.4) | works; six broken rules are caught | 15 to 19, macOS and Linux x86-64 | [`runtime/tests`](../../runtime/tests/) |
| Text, arrays, `Pod` views, NULLs, both kinds of set-returning function, parked aggregate states, flat types, UTF-8 checks (03: P1 to P6, P13, P14, P17; 08: STORE-P1) | works; element-by-element writes are slower than planned | 15 to 19, macOS and Linux x86-64 | [`probes/types`](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/types) |
| One source projected for each major, generated SQL in order, tombstones for removed symbols, `@derive` limits, slot layout (04) | works | 15 to 19, macOS and Linux x86-64 | [`probes/codegen`](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/codegen) |
| Chained hook, FDW with state, LWLock guard, worker, SPI's `read_only` rule, settings; 23 wrong programs refused (05) | works | 15 to 19, macOS and Linux x86-64 | [`probes/api`](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/api) |
| CLI in Blood, `pkg/pg` over a socket, relocated image, a server test runner, editor service, parallel builds, the Linux link, ASan, Valgrind (06: R1 to R11, P1 to P3, P5, P8) | works | 15 to 19, macOS and Linux x86-64 | [`probes/tooling`](https://github.com/eeeebbbbrrrr/pgood/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/tooling) |

## Hazards found on the way

Behavior of Blood 0.0.19 that the design has to respect:

- **A closure passed to C exits the process when it traps**, with status 101. A named `@c_fn` is contained. PGOOD never passes closures to C. ([issue](https://github.com/eeeebbbbrrrr/blood/issues/1))
- **The ownership checker has two holes that compile and read freed memory** (00, section 4.3): a generic function that returns its type parameter from two sources, one of them a callback (`Vec.fold`, `Map.update_or_insert`), and `Vec.append_copy`. PGOOD tells authors, and does not refuse them. ([issue](https://github.com/eeeebbbbrrrr/blood/issues/3))
- **`mut` on a parameter does not end borrows** unless the body writes the parameter or passes it to a service operation.
- **On Linux, two Blood libraries loaded without an export list share names**: the second calls into the first, and with an older boundary that crashed the backend. Every PGOOD library links with one.
- **Deep recursion is a segmentation fault**, not a trap. Recursive code calls `check_stack_depth()`. ([issue](https://github.com/eeeebbbbrrrr/blood/issues/2))
- **A null address turned into a typed pointer traps.** Addresses cross as `u64`.
- **Blood drops a local after its last use**, not at the end of its scope, so an address can outlive its owner within one function.
- **A trap inside a `std.hot` box leaves the box taken** until an empty value is put back.
- **Trait methods cannot use services, services cannot have generic operations**, and `split` over a `view str` made in the same body is refused.
- **x86-64 builds use AVX2 by default**, and kill the backend on an older CPU.
