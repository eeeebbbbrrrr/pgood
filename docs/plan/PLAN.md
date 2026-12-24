# The PGOOD plan

Read this first. It says what gets built, in what order, what could go wrong, and what needs a decision from you. The details are in the specs it links to.

**Where it stands.** An author can write, test, release, upgrade and package an extension today, on Postgres 15 to 19, on macOS arm64 and Linux x86-64 and arm64. The [examples](../../examples/README.md) are complete extensions, `bloodstore` is one of real size, and [the tutorial](../tutorial.md) is run from its text. No release has been made. [Section 4](#4-milestones) says for each milestone what is done and what is not, and [section 9](#9-gaps-stated-plainly) what is missing.

RAN in these documents means compiled and executed: on Blood 0.0.19 or on [the later commit that PGOOD now needs](../../tool/blood/README.md), against Postgres 15.19, 16.15, 17.11, 18.6 and 19rc1 on macOS, and against Debian's release servers on Linux. What began as probes is now tests of the real code ([PROBES.md](PROBES.md)).

| Document | Contents |
|---|---|
| [REQUIREMENTS.md](REQUIREMENTS.md) | What was asked for, R1 to R20, and what is out of scope |
| [PACKAGES.md](PACKAGES.md) | Every package, on one page |
| [00](00-architecture.md) | The shared contract: errors, lifetimes, services, projection, build |
| [01](01-bindings.md) | Reading headers, `pgsys`, C wrappers |
| [02](02-runtime-safety.md) | Frames, errors, memory contexts, subtransactions, state |
| [03](03-types-and-calls.md) | Data types, copies, functions, sets, aggregates |
| [04](04-codegen-and-schema.md) | Annotations, glue, SQL, upgrades |
| [05](05-postgres-api.md) | SPI, settings, hooks, workers, shared memory, access methods |
| [06](06-tooling-and-testing.md) | The `pgood` command, servers, tests, packaging |
| [07](07-rules-and-pgapi.md) | Rules and the generated API over all of Postgres |
| [08](08-bloodstore.md) | The proving ground: `bloodstore`, an hstore equivalent |
| [PROBES.md](PROBES.md), [90](90-review.md) | What has been tested; the adversarial review and what was done about it |

## 1. What PGOOD is

**PGOOD learns how Postgres's internal functions must be used, from Postgres's own source, and gives that to Blood's compiler.** A C prototype does not say who owns a result, what it points into, or that the call needs a transaction. The source and its callers do. PGOOD infers these contracts by program and generates Blood that states them:

| Learned from Postgres | Stated in Blood |
|---|---|
| callers always release the result with `table_close` | a `linear` value that must be closed exactly once |
| the result points into an argument, or into the current memory context | a borrow, `from { .. }` |
| the result can be NULL | `Option` |
| the function can raise an error | `fails` |
| it needs a transaction, or runs only in certain callbacks | a service in `needs` that only those entry points provide |
| callers always hold a lock | an argument whose type is the lock |

Four rules follow from this, all in [REQUIREMENTS.md](REQUIREMENTS.md):

- **Misuse is caught at compile time or not at all.** PGOOD adds no runtime checks for it. What the types cannot catch is documented, and is the programmer's decision.
- **There is no logic in C.** C is generated wrappers, generated entry points and one small helper that catches a Postgres error.
- **Cleanup after an error belongs to Postgres.** PGOOD does not repair Postgres's state.
- **Only what Postgres's headers declare is bound**, with the types those declarations refer to. What cannot be resolved is left out with a warning.

00 to 08 follow these rules. Where an older passage does not, the requirements win.

PGOOD ships as two things: libraries that make Postgres usable from Blood, and one command, `pgood`, that does what `cargo pgrx` does. Both are written in Blood. There is no Rust. C appears only where Postgres requires it: catching an `ERROR` needs `sigsetjmp` in a C frame.

An extension is an ordinary Blood package with annotations:

```blood
namespace geo

/// Zero-copy: `name` is Postgres's own memory.
@pg.fn(name: "geo_shout", immutable, strict)
pub fn shout(name: str) -> str { name.to_upper() + "!" }

@pg.fn(name: "geo_places", stable)
pub fn places() -> i64 needs { pgood.Spi } fails { pgood.Error } {
    pgood.Spi.get_i64("select count(*) from geo_places")?
}

@pg.only(min: 17)
priv fn explain_option() -> str { "serialize" }
@pg.only(max: 16)
priv fn explain_option() -> str { "settings" }
```

```sh
pgood init                 # install the pinned Blood; build or register Postgres 15 to 19
pgood new geo && cd geo
pgood run 17               # build, start a private server, open psql with the extension loaded
pgood test all             # pure tests and in-server tests, on every major
pgood package 17           # files for the Postgres on this machine
```

*(Illustrative: Queries are written `cx.value(..)` and `cx.rows(..)` now: [Queries](../queries.md). `pgood init` does not install Blood: it comes with PGOOD.)*

What an author gets that is worth the trouble:

- **A signature tells the truth.** `needs { pgood.Spi }` means that a function runs SQL. No `needs` means pure Blood, testable without a server.
- **Postgres errors are values.** They run `defer`, can be inspected, and reach the client unchanged. A trap becomes an ordinary SQL error, and the backend survives.
- **Misusing a Postgres function is a compile error wherever Blood's types can express the rule**: a relation left open, a row read after its scan moved on, memory used after its context was reset.
- **All of Postgres is reachable**: raw through `pgsys`, and with ownership, nullability and errors handled through `pgapi`.

### Supporting several Postgres versions

Blood has no conditional compilation beyond the operating system, and checks both branches of a constant `if` (P4). So PGOOD supplies it. `@pg.only(min: 17)` can stand before a function, type, field, parameter, match arm or statement. The tool reads the source, blanks out what does not apply to the major being built, and hands Blood one tree per major with **every line and column unchanged**, so errors point at your file. Bindings are generated from the headers of each Postgres you build against. Usually no gate is needed: `pgood` and the generated API absorb the difference, or name it when they cannot. All five majors can be installed, run and tested side by side.

### Do we have to write a C preprocessor and parser?

**No.** `clang` reads the headers, and our generator, in Blood, reads clang's JSON output. Blood already requires clang, so this adds no dependency. This works for all five majors: 18.6's headers are read in a few seconds, and the generated bindings compile, link and match C's own layouts (01). What clang drops, macros that are not constants, is handled by letting C compile them in a shim. The source analysis for the rules uses clang as well (F9). What remains for us is a small parser for C *type strings*, such as `const char *(*)(int)`. Blood's own source is read with Blood's own parser, linked into the tool (06, section 4.4). Both save us the largest piece of work this project could have had.

## 2. Key decisions

| Decision | Why | Where |
|---|---|---|
| Every call from Postgres enters through a generated C entry point, and every Postgres call that can fail goes through a generated guarded wrapper. Errors cross Blood as `fails` values. | `longjmp` over a live Blood frame skips cleanup and corrupts state. Verified on five majors. | 00 §3, 02 |
| A caught error is raised again when Blood returns, unless the author recovers from it by name; it cannot be swallowed by accident. | Continuing after an unhandled `ERROR` leaves locks and memory wrong. A control without this crashed the server. | 00 §3.4 |
| After an error, Postgres's abort releases what Postgres owns. | PGOOD would otherwise repair Postgres's state case by case. | 02 |
| A canceled query stays canceled, even in a loop that recovers from errors. | Otherwise a loop over bad rows ignores Ctrl-C. PL/pgSQL has the same rule. | 02 §5.2 |
| Memory contexts are linear values, and Postgres data carries a view of its context. | The nearest thing to Rust's lifetimes that Blood can check. | 00 §4 |
| Capabilities are services: a few core ones, plus one generated per Postgres header. | One bundle says nothing, and read/write does not fit hooks or access methods (R11). Postgres already maintains the division into headers. | 00 §5, 07 §3.5 |
| What headers do not say about Postgres's internals is inferred from its source and callers. What cannot be inferred is a rule, written once with evidence. `pgapi` is generated from both. | Nobody can maintain hand-written wrappers for ten thousand functions over five majors, or check ten thousand hand-written rules. | 07 |
| A misuse is a compile error or a sentence of documentation, never a runtime check. | The programmer decides. Checks in C are logic to maintain and cost to pay. | 07 §3, §8.2 |
| Bindings are generated per Postgres install and cached, never shipped. | Layouts depend on assertions, ICU and the CPU. A debug server and a distribution's packages need different ones. | 01 §9 |
| The tool generates a workspace per major. Blood never compiles your tree directly. | Blood rejects unknown annotations, has no version flags, and grants `std.Unsafe` only to local packages. | 00 §6, §7 |
| State that outlives a call is parked in Postgres memory and dropped by its context. | Survives errors and traps, with no limit on the number of states. | 02 §6.4 |
| Development servers run from a private, relocated copy of the install. | Nothing is written to your real Postgres. Each checkout has its own server, port and files (R16). | 06 §5 |
| One PGOOD release pins one Blood version. | Blood promises no compatibility, and we depend on undocumented details, each with a probe. | 00 §8 |

## 3. The architecture on one page

```text
 build time                                         run time, inside a backend

 Postgres source ─► tool/analyze ─► contracts ─┐
 Postgres headers ─► clang ─► tool/headers ─┐  │     Postgres
 rules/ (what cannot be inferred) ──────────┤  │        │ calls
                                            ▼  ▼        ▼
                                      tool/bindgen   C entry point  ── generated; calls Blood
                         pgsys, pgapi, C wrappers       │
                                            │           ▼
 your source ─► tool/source ─► projection ──┤        glue (Blood)  ── converts arguments, provides services
      │          (one per major)            │           │
      └─► items ─► tool/schema ─► SQL       │           ▼
                         │                  │        your code
                         └─► glue ──────────┤           │ needs { .. }
                                            ▼           ▼
                         blood build ─► static lib   pgood, pgapi  ── layers over std.Unsafe
                                            │           │
                         clang ─► geo.so ◄──┘           ▼
                                                     C wrapper ── generated; PG_TRY, an ERROR becomes a value
                                                        │
                                                        ▼
                                                     Postgres
```

On the way out, a `fails` value or a trap returns through glue to the C entry point. Only there, with no Blood frame left, is it raised as a Postgres `ERROR`.

## 4. Milestones

M0 to M7 make the first version: Blood code calls any Postgres function, and Postgres calls Blood through hooks and callbacks, with the compiler checking both ways. Queries and settings get safe APIs too. Those around workers, WAL and the like are the next version (M8). Each ends with something that can be demonstrated, and the riskiest assumptions come first. There are no dates. Each milestone below has its state: what is done, what is not, and what was dropped.

### M0. Evidence

Turn scratch programs into a conformance suite and settle Linux. Nothing that depends on how libraries link should be built before this.

**Items:** AR-1, 2, 3; BINDINGS-W1; RUNTIME-W1; TYPES-W1; CODEGEN-W1; API-1; TOOLING-1; RULES-W3.

**Exit:** one command runs every kept probe, with its negative controls, on macOS arm64, Linux x86-64 and Linux arm64. The export list, symbol check and CPU baseline work on Linux, or their fallbacks are adopted in 00 and 06. The analyzer covers five majors. RULES-P3 has measured how often a drafted rule is wrong, and RULES-P8 how much can be inferred instead. The runtime's probes pass without logic in C.

**State: done.** The probes became tests or were deleted. A drafted rule was wrong in 3.1% of cases (RULES-P3), and 83 to 85% of functions can be inferred (RULES-P8).

**Parallel:** the seven probe moves are independent. Linux needs AR-1 only.

### M1. A boundary that can be trusted

The error boundary and the server tooling, tested without any of the later layers, and the inference that everything after M1 is generated from.

**Items:** RUNTIME-W2, 3, 6, 14; BINDINGS-W2, 3; TOOLING-3, 4, 5, 7; RULES-W13; AR-11, 12.

**Exit:** P1 to P6 and F1 to F4 pass with the real runtime on assert builds of five majors and three platforms. `pgood pg install`, start and stop work, and two worktrees run at once without sharing anything. The projector keeps every position on its corpus.

**State: done.** AR-11 is closed without a lint, because Blood refuses the programs (00 §4.3).

**Parallel:** four tracks: the error boundary; header reading; inference; tool foundations.

### M2. Bindings in both directions

Every function an extension may call, and every place where Postgres may call the extension, with what inference learned about each.

**Items:** BINDINGS-W4, 5, 6, 7, 9, 10, 13; RUNTIME-W4, 5, 9; TYPES-W2; RULES-W1, 2, 5, 8, 9; API-23; AR-9.

**Exit:** `pgsys` for five majors on three platforms, with every layout proven when they are made. `pgapi.access_table` and `lsyscache` generated from rules and called in a real server (RULES-P4). Hooks and callback tables have inferred contracts, and Postgres's own callbacks satisfy them. Every function of every major is listed as full, partial or left out. The rejection suite runs.

**State: the bindings and both directions are done**, on three platforms. `pgapi` is generated from inference, called by the examples in real servers, and refuses [the misuses that it covers](../../tool/bindgen/tests/programs/refused.blood). `typed.txt` beside the bindings counts what is full, partial and left out, and the diff of `rules/contracts.jsonl` shows what a new release changes. Macros with arguments are functions of `pgsys` (BINDINGS-W9) and of `pgapi`, with contracts inferred like those of functions. The workflow for answers runs through the tools (RULES-W9): a second reader checked 524 answers and found 20 wrong (3.8%), against 11.3% of the first drafts.

**Parallel:** once BINDINGS-W4 has a model, work on what inference left open starts and **continues alongside everything until M6**.

### M3. The first extension built by the tool

`pgood new`, `build`, `run` and `test`, for functions over basic types and for hooks and callbacks. From here PGOOD tests itself with its own test runner.

**Items:** TOOLING-6, 8, 9, 10, 11; CODEGEN-W2, 3, 4, 5, 6, 16; TYPES-W3, 4; RUNTIME-W7, 10; BINDINGS-W11; RULES-W4, 6, 7; API-2, 3, 6, 21.

**Exit:** on a clean machine, five commands go from nothing to a query against a new extension, on each platform. The extension calls Postgres through generated bindings, and Postgres calls it through a hook and through a table of callbacks. Forty wrong programs, callbacks among them, report errors in the author's file at the right place.

**State: done**, on macOS arm64, Linux x86-64 and Linux arm64. 59 wrong programs with 121 mistakes are told at the author's line. `pgood check` also compiles the test version, so what it accepts can be built.

**Parallel:** 04's generator, 03's types and 06's project model, joined at CODEGEN-W5 and TOOLING-9; callbacks after CODEGEN-W5.

### M4. SQL types

What SQL can hand to a function and take back: arrays, rows, sets, custom types with operators, aggregates.

**Items:** TYPES-W5, 6, 7, 12, 13, 14, 15; CODEGEN-W7, 8, 9, 17; TOOLING-12.

**Exit:** example extensions with a custom type and its operators, a set-returning function, an aggregate and a hook pass on every major and platform, from one source tree each, under the fault sweep. An index and an aggregate built on the custom type agree with built-in equivalents. Other people could try PGOOD now, as a preview and not as a release.

**State: done.** The allocations of [the runtime's tests](../../runtime/tests/) and of `bloodstore` were made to fail one at a time (06, section 10): all of them in most tests, and a sample in those with thousands. `Any` and types with a modifier are done. Expanded arrays wait for the next version; multiranges, `bit`, `path` and `polygon` are a `pgsys.Datum` (03, section 15). Dropped: `@pg.opclass`, since `CREATE OPERATOR CLASS` in `@pg.sql` does the work.

**Parallel:** types and aggregates; the fault sweep.

### M5. bloodstore and the remaining types

**Items:** STORE-W1 to STORE-W7; TYPES-W8, 9, 10, 11, 16, 18; RUNTIME-W11, 13, 15; TOOLING-16, 16a, 17.

**Exit:** `bloodstore`, the hstore equivalent of [08](08-bloodstore.md), agrees with contrib `hstore` on every shared operation and beats it in the two measured cases. Its index support uses generated bindings only. `pgood lsp` and `bench` work.

**State: `bloodstore` and the types are done**: it agrees with `hstore` on generated input, with subscripts, btree, hash, GIN and GiST. [08](08-bloodstore.md) has the measurements. `pgood lsp` (TOOLING-16) and `pgood bench` (TOOLING-17) work. For the next version: Valgrind and sanitizer modes (TOOLING-15), helpers for properties (TOOLING-14).

**Parallel:** wide. Types and tooling are mostly independent.

### M6. Complete coverage

**Items:** RULES-W10, 12; BINDINGS-W14.

**Exit:** every function that `contrib`, `src/pl` and `src/test/modules` use has a contract that was read from the C source, in five majors. Every other one says that its contract is inferred, or is only in `pgsys` (R14). `pgood show` states what each item owns, requires and does not check. Dropped: "zero unreviewed". Reading thousands of functions that no extension calls would hold back those that all of them call.

**State: under way.** [`rules/reviewed.jsonl`](../../rules/) has 2,864 answers for 1,997 functions, and 2,458 of them are whole contracts that somebody read from the C code. All 1,290 functions that `contrib`, `src/pl` and `src/test/modules` use have one, on each major and in both minors of it that we read (07 §8.4). Of the 420 macros that they use, 374 have a contract that is inferred, and says so. `pgood show NAME` says what an item owns, needs and does not check. Audits found that 7 of 100 whole answers were unsafe, and 18 of 50 inferred contracts (07 §8). What inference leaves open is marked `OPEN` in the comments of `pgapi`, and what it cannot give is raw in `pgsys`. `pgood show` also says what to write in place of a macro that is not bound (BINDINGS-W14).

### M7. Complete first implementation

Upgrades, packaging and proof on machines that are not ours.

**Items:** CODEGEN-W10, 11, 12, 13, 14, 15; TOOLING-13, 18, 19, 20, 21, 22; API-4, 4b, 5, 22.

**Exit:** the pgrx examples that 05 §14 wants pass on every major. A tar package built in Debian, Ubuntu and RHEL-family containers installs, loads, upgrades and is removed. `ALTER EXTENSION UPDATE` from each earlier version equals a fresh install. A clean machine follows the tutorial with only the documented prerequisites.

**State: upgrades, archives, `package`, libraries with their version in the name for those who want them, the tutorial and `doctor` are done**, and so are `pgood regress` (TOOLING-13) and a test that compiles every block of the documentation (TOOLING-20). `pgood upgrade` writes the script from one version to the next and proves it (R20, CODEGEN-W13; it was planned for M8). **The safe APIs of this version are done too**: queries with cursors and kept plans, procedures that commit (API-4, 4b), and settings (API-5). See [Queries](../queries.md). An upgrade from each released version is compared with a new extension, and archives were tried in bare Debian, Ubuntu and AlmaLinux on x86-64 and arm64. `tool/linux/strict` runs the tests with AddressSanitizer, without Postgres's caches, or with each allocation failing once, and `tool/release/try` builds without a network (TOOLING-21). Comparing the SQL of majors needs no code: a `diff` of what `pgood expand` prints (CODEGEN-W11). For the next version: a library with its version in the file name (CODEGEN-W10). There is no release: making one is the maintainer's decision.

The checklists are [06, section 2.1](06-tooling-and-testing.md#21-coming-from-cargo-pgrx) and the parts of [05, section 14](05-postgres-api.md#14-parity-with-pgrx) that need no safe API.

### M8. Next version: safe APIs

Designed by hand on top of a boundary that works. Until then, extensions reach all of this through generated bindings.

**Items:** API-7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20; TOOLING-8b, 14, 15, 16b, 18b, 23; AR-10; TOOLING-2; RUNTIME-W8; BINDINGS-W8, 12; RULES-W11.

The last six, from AR-10 on, are dropped or closed. They are here so that no milestone waits for them; their rows say why.

**State: not begun as safe APIs.** Triggers came early, as `@pg.trigger`. The others are used through `pgapi` and `pgsys`, and the examples show how: subtransactions, a worker, shared memory, transaction callbacks, logical decoding, planner trees.

That is: triggers, workers, shared memory, WAL and row writes, caches, planner trees, foreign data wrappers, custom scans, access methods, decoding and parallel scans. Also postponed: a launcher that picks the pinned release, editor extensions, `.deb`, `.rpm` and PGXN output, `[[library]]`, headers and macros of an author's own (`[bindings]` in `pgood.toml`), a fixed port for a development server, and `pgood install --remove`, `run --wait-debugger` and `symbolize`.

### Order of work

1. What the milestones above left open and authors would meet first: queries (API-4), procedures that commit (API-4b) and settings (API-5) are done.
2. The contracts that inference leaves open (M6). The functions that extensions use most have answers. This is most of the work that is left.
3. A first release, when the maintainer wants one.
4. The other safe APIs (M8).

### Critical path

```text
AR-1 → RUNTIME-W1 → ... → CODEGEN-W5 → TOOLING-9 → TOOLING-11       done
      → RULES-W13 → API-23 → RULES-W6, W7 → API-3 → API-6, API-21   done (callbacks)
      → RULES-W2 → RULES-W9 → RULES-W10 (M6) → TOOLING-21           open: RULES-W10
```

**RULES-W10 is the largest item by volume**, and what is left of the critical path. Drafting by agents measured 11.3% wrong, 3.1% after one refuter (07 §9.1), which is why inference (RULES-W13) came first: it decides how much is left to draft.

## 5. Risks

In order of how much they would hurt.

| # | Risk | What we know | Response |
|---|---|---|---|
| 1 | **Linux behaves differently**: hiding symbols, dropping unused wrappers, thread-local state, `fork` | It does not, where we looked: all suites pass on x86-64 and arm64. | `tool/linux/run` before a change to linking, builds or bindings counts as done. |
| 2 | **A Blood release breaks us**, or removes a detail we use | It is pre-alpha. Five undocumented dependencies are listed in 00 §8. | One pinned version, a conformance suite, a mirror of each release, adoption only when it pays. |
| 3 | **The rules are wrong or never finished** | The analyzer works at scale. Drafts by agents were 3.1% wrong after a refuter, above the 2% target. About 1,600 functions per major return pointers whose ownership must be known. 83 to 85% of functions get a signature without one, on each major (RULES-P8). | Infer first. Keep what is proved apart from what is only a habit of callers. `Option` and guards by default, a second agent for what is drafted. |
| 4 | **Blood's checker misses an escape**, so a safe function reads freed memory | Every program we wrote to break it was rejected, once the API was shaped right. One builder API had a hole. Blood calls its checker incomplete. | A rejection suite that blocks upgrades; freed memory is overwritten in our Postgres builds; the docs say "catches", not "guarantees". |
| 5 | **Traps leak** what the frame owned, and long-lived pooled backends collect it | About 32 bytes for a small `Vec`. `defer` does not run. | Input errors are never traps, and the documentation says it. |
| 6 | **Stack overflow is a crash**, not an error, when a frame is very large or Blood recurses without `check_stack_depth` | Blood allows 16 MiB frames; Postgres keeps 512 KiB spare. | Documentation, and upstream request U5. |
| 7 | **Build time or memory grows too large** with every struct and accessor | In a small extension `pgood check` takes 0.4 s after a changed body, 0.7 s after a new function, 6 s after a new type, and 0.03 s if nothing changed. The first build of a project takes about a minute. | Bindings are made once for each Postgres and shared. Generating only the headers that a project uses stays possible. |
| 8 | **C on the wrong side of the boundary**: something throws that was listed as safe | The analyzer found that harmless-looking functions can throw. | The list has 12 names, and only the runtime uses them. |
| 9 | **x86-64 libraries crash on older CPUs** | Blood targets AVX2 by default. | Archives and packages always set the baseline. |
| 10 | **Scope** | 139 work items, 29 of them for the next version or dropped. | What is there is useful without the rest. M8 is the next version. |

## 6. Open probes

What was asked, and what is still open. Most were answered by building the thing, and its tests keep the answer. "Decides" names the design branch. The full entries, with programs and expected results, are in the spec for each prefix.

| # | Probe | Question | Decides | By |
|---|---|---|---|---|
| 1 | **Linux link** | **Answered on x86-64 and arm64.** The export list hides everything else, and comparing undefined symbols finds what the linker accepts | | done |
| 2 | **Linux behavior**: RUNTIME-P12, TYPES-P7, API-P10, BINDINGS-P1, CODEGEN-P10 | Do all results repeat on x86-64 and arm64, with distribution servers? **Answered: yes** | no code is for one platform, but for links and crash reports | done |
| 3 | TOOLING-P5 | Does a `BLOOD_CPU=generic` library run on a baseline CPU? (It contains no AVX2, std included: answered.) | require v3 and check at load | M0 |
| 4 | RULES-P3 | How often is a drafted rule wrong? | **Answered: 3.1% after refutation, above the 2% target**, nearly all missing preconditions. Agents draft, with a stricter workflow and more `raw` | done; repeated in M2 with the tools |
| | RULES-P8 | How much of a function's contract can be inferred from source and callers, and how often is it right? | **Answered on five majors**: 83 to 85% have nothing open. In a blind sample 68 of 74 claims were right, and the 6 wrong ones refuse good code; 7 of 14 silences hid a requirement. Postgres's own code breaks 1% of the claims. Agents get what is open | done; repeated per major |
| 5 | RULES-P5 | How much do derived facts change between versions? (P2, whether they are right, is answered in 07.) | what to hash | M2 |
| 6 | A15, A16, A13 | **Answered.** Anchors hold through every holder; settings can be faked in tests; an external package cannot depend on `pgood` | 00 section 4.3 (AR-11, closed without a lint); `[[library]]` | done |
| 7 | BINDINGS-P7, P8, P9 | Does the clang route hold for every type, layout and compiler flag? **Answered: yes**, on five majors, with and without assertions | one reader for all | done |
| 8 | RUNTIME-P17, P18 | Does a failed load recover? (P16, a call after `COMMIT`, is answered: it is right.) | refuse reload | M1 to M3 |
| 9 | RUNTIME-P15, P20 | **Answered.** Blood can run during an abort, and inside the log hook | | done |
| 10 | RULES-P4 | Does the generated API work in a real server? **Answered: yes**; the examples use it. Services with hundreds of functions are fine | the shape of `pgapi` | done |
| 12 | TOOLING-P9 | How large and slow are complete bindings? **Answered**: seconds to make, once for each Postgres, and what is not used costs nothing in the library | the whole API | done |
| 13 | TOOLING-P7, P8, P4 | Is the toolchain isolated? Do parallel builds corrupt a cache? Do images work with split distribution layouts? **Answered**: a cache per project; images work with Debian's layout | | done |
| 14 | CODEGEN-P12, P13, P15, P11 | Do parallel aggregates work? **Answered: yes.** Does glue scale to 1,000 functions? Open | one glue file or many | open |
| 15 | RUNTIME-P13, P19, TYPES-P12, P19, RULES-P6 | Is parked state right in caches, after `fork`, in parallel plans, and after an extension is recreated? **P19 is answered: yes**, with enums, composites and arrays of them, after a rollback and in another schema too | accessor form; which entries may own state | M3 to M4 |
| 16 | TYPES-P10, P18 | Is the packed format stable? (P5, flat types as designed, is answered: yes.) | our own codec | M4 |
| 17 | TYPES-P9, P11, P15, P16 | Is the `jsonb` reader right? Arrays in place? Other encodings? | fallbacks that cost a copy or a call | M3 to M5 |
| 18 | TOOLING-P3 | Is Blood code clean in a `USE_VALGRIND` server? (P6 is not needed; P2, ASan, is answered: yes.) | which memory tools our tests can trust | M8 |
| 19 | API-P6, P7, P8, P9, P11, P12, P13 | Cost per row of callbacks; parallel scans; recovery; tree walking; deep hooks; shared memory | batching; raw-only features | M4 to M5 |
| 20 | RUNTIME-P14 | Do soft errors work with `COPY ... ON_ERROR`? | soft errors, or hard ones only | M5 |

## 7. Requirements traced

| Requirement | Specs | Work items | Milestones |
|---|---|---|---|
| R1 bindgen | 01 | BINDINGS-W2 to W13 | M1, M2 |
| R2 schema generation | 04 | CODEGEN-W2 to W6, W15 | M3, M7 |
| R3 errors both ways | 00 §3, 02, 06 §10 | RUNTIME-W2 to W4, W9, W15; TOOLING-12; AR-12 | M1, M2, M4, M5 |
| R4 direct access | 00 §5.2, 01, 05 §13 | BINDINGS-W5, W6; API-21 | M2, M3 |
| R5 memory contexts | 00 §4, 02 §6 | RUNTIME-W5, W7 | M2, M3 |
| R6 zero-copy types | 03 | TYPES-W2 to W7, W10, W13 | M2 to M5 |
| R7 development environment | 06 | TOOLING-3 to TOOLING-22 | M1 to M7 |
| R8 multiple versions | 00 §6, 01 §9, 06 §5, 07 §2 | TOOLING-3 to TOOLING-6; BINDINGS-W10, W11, W13 | M1 to M3; every exit criterion names five majors |
| R9 command in Blood | 06 §4 | TOOLING-5, TOOLING-6, TOOLING-8, TOOLING-9 | M1, M3 |
| R10 no Rust | 00 §2.3, 06 §21 | review; nothing checks the repository's languages | all |
| R11 extension points | 05 §5, §11; 07 §5.4, §5.5 | API-23; RULES-W6 to W8; API-3, API-6, API-21. Safe APIs: API-13 to API-16, API-20 | M2, M3; M8 |
| R12 schema descriptions | 04 §2 | CODEGEN-W2, W6 to W9 | M3, M4 |
| R13 generated, not maintained | 07; 05 §0 | RULES-W1, W5 to W7, W13; BINDINGS-W6, W9; API-23 | M1 to M3 |
| R14 complete coverage | 07 §2, §7, §8 | RULES-W2, W4, W9, W10 | starts in M2, done in M6 |
| R15 generated on demand | 01 §9, 06 §6.1, §12.2 | BINDINGS-W11; TOOLING-18 | M3, M7 |
| R17 interrupts | 00 §3.6, 02 §5.2 | RUNTIME-W4 | M1, M2 |
| R18 Linux and macOS | 06, PROBES P7 | AR-2, TOOLING-1 | M0, then every milestone |
| R19 proving ground | 08 | STORE-W1 to STORE-W7 | M5 |
| R20 upgrade scripts | 04 §11 | CODEGEN-W12 to W14 | M7 |
| R16 parallel work | 06 §3.1, §5.4, §5.5, §8.4 | TOOLING-4, TOOLING-6, TOOLING-11 | M1, M3 |

## 8. What we would ask Blood for

None of these blocks the plan. Each would delete something we would otherwise maintain. The list with reasons is in [00, section 8](00-architecture.md#8-blood-version-policy).

| Priority | Request | What it removes |
|---|---|---|
| 1 | U1, U6: turn an address and length into a slice, read-only and writable | the one layout trick all zero-copy reads depend on |
| 2 | U3: contain a trap in a closure passed to C; U5: trap on stack overflow in library builds | two ways to lose the whole backend |
| 3 | U2: let a root grant `std.Unsafe` to a named dependency | tool-managed copies of `pgood` |
| 4 | U4: attributes with arguments on functions; U9: generic service operations | much of projection; per-type helpers |
| 5 | U7, U10, U11: atomics at an address, `split` over a `view str`, structured diagnostics and server error fields | extra wrappers, a workaround, text parsing |

## 9. Gaps, stated plainly

- **Linux arm64 is tested now and then**, in a virtual machine and not on a server of that kind. The last time all suites passed on five majors, and so did the archive in Debian 12, Ubuntu 24.04 and AlmaLinux 9, and the tutorial in Debian 13.
- **No musl and no Intel Macs.** Blood does not support musl, and has no toolchain for Intel Macs, so neither does PGOOD.
- **Inferred contracts are incomplete.** 83 to 85% of internal functions have nothing open, but where the tool says nothing, something may be missing: half of the silences sampled hid a requirement, mostly a page lock, and those accept bad code (07 §1). 1,997 functions have an answer that was read from the C code (M6).
- **No safe APIs yet for workers and shared memory, which are for the next version.** Extensions that need them work, as the examples show, but with more code and more to know than in pgrx.
- **No Valgrind or sanitizer mode for an extension's author.** `tool/linux/strict asan` runs in this repository only. `pgood test` has no `--json` yet.
- **No equivalent of Cargo's features.** Code is gated by major only. That is left to Blood.
- **There is no release.** Archives are made by hand, on a machine of each kind (06 §12.4).
- **Nobody has estimated effort.** This plan orders the work; it does not date it.

## 10. Questions for you

| # | Question | Recommendation |
|---|---|---|
| 1 | How much of the rule review do you want to do yourself? | **Answered: none of the internals.** What inference cannot settle, agents settle from how Postgres's own code calls each function (07 §8). |
| 2 | May planning end and M0 start? | **Answered: yes.** |
| 3 | When does the first release come out, and under which name? | When you have used it. Everything that a release needs is there. |

Settled: `pgsys`, `pgapi` and `pgood` stay the working names. Nothing is filed with the Blood project; what we need goes into the maintainer's fork. Nothing runs on GitHub. Feature gates, signing and Windows are out of scope.
