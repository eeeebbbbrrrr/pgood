# Requirements

Set by the maintainer. Every other document serves these; `PLAN.md` traces each one to specs, work items and milestones.

| ID | Requirement |
|---|---|
| R1 | **Bindgen.** Our own generator for the Postgres headers. |
| R2 | **Schema generation.** Extension SQL comes from Blood source. |
| R3 | **Postgres error handling**, correct in both directions. |
| R4 | **Direct access.** Extension authors can use Postgres pointers and call Postgres functions from their own Blood code, not only through safe wrappers. |
| R5 | **Memory contexts.** Ergonomic interoperability: allocate in, switch, create and reset contexts, tie values to them, and move data between Blood-owned and palloc memory. |
| R6 | **Zero-copy types.** Higher-level abstractions that share data between Blood and Postgres types in both directions, including varlena and TOAST. **Every argument of variable length, of any type, is read where Postgres has it. A copy is made only when the code changes the value or keeps it.** This is the default, not something an author asks for. |
| R7 | **A complete development environment** in the spirit of cargo-pgrx, able to support full-fledged extensions. |
| R8 | **Multiple Postgres versions**, both in the development environment and in extension code. One source tree supports several majors. |
| R9 | **The command-line tool is written in Blood.** |
| R10 | **No Rust in this project.** |
| R11 | **Extension points.** Proper Blood support for hooks and for tables of callbacks: planner and executor hooks, index access methods, table access methods and the like. Neither one catch-all service nor a general read/write split describes this API surface. |
| R12 | **Schema descriptions.** Authors can fully describe what they export to SQL: the equivalents of pgrx's `#[pg_extern]`, `#[pg_operator]`, `#[pg_cast]`, `#[pg_aggregate]`, `#[pg_trigger]`, the type and operator class derives, and custom SQL. |
| R13 | **Generated, not hand-maintained.** Bindings and wrappers for Postgres's internal APIs, including hooks and callback tables, are generated from the headers and the source for every supported major. No hand-written Blood that tracks those APIs version by version. |
| R14 | **Complete coverage up front.** The rules that describe Postgres's internal APIs to the generator cover the whole surface before the first release, not a popular subset: every function, struct, global, hook and callback in the server headers of every supported major. Each has a recorded verdict with evidence. "Raw only, because ..." is a valid verdict; "not looked at" is not, and the build reports any that remain. |
| R15 | **Bindings are generated on demand** from the headers of the Postgres being built against, not shipped. Developers work against a debug build; packaging uses the server headers of the target distribution. |
| R16 | **Parallel work.** Several people or agents can develop and test the same extension at the same time on one machine, without sharing ports, servers, data or installed files. |
| R17 | **Interrupts.** Postgres's `CHECK_FOR_INTERRUPTS` is supported in Blood code, and catching errors never swallows a query cancel or statement timeout. |
| R18 | **Linux and macOS** are both proven, not assumed. |
| R19 | **A real extension as the proving ground:** an equivalent of contrib `hstore`, with its own storage format, functions, operators and index support, better than the original where we can manage it. pgrx's examples serve as smaller cases. |
| R20 | **Upgrade scripts are generated from version to version**, and proven equal to a fresh install. What would lose data or break what users built on is never done in silence: the author decides. |
| R21 | **Installing is one command.** A script on GitHub, run through curl, puts everything into `~/.aorta`: the `aorta` command, our build of Blood, and whatever else is needed. **It builds from source on the user's machine; the project gives out no programs.** The one program that it gets is an official release of Blood, by its checksum, to compile our fork with. It says how to get `aorta` onto the `PATH`. Nothing else on the machine changes. |

Work follows the milestones of [PLAN.md](PLAN.md), starting with M0.

## Scope decisions

- **First version: the boundary, working in both directions.** An extension can call any Postgres function, and Postgres can call the extension through hooks and callbacks, with Blood's compiler checking whatever the generator can work out. Complete API coverage means complete bindings. There is no 1.0 definition yet, for Aorta or for Blood.
- **Callbacks are first class, from the first version.** The generator infers what Postgres guarantees when it calls the extension and what the extension owes in return, as it does for calls into Postgres.
- **Safe APIs for SPI and settings are part of the first version.** Most extensions need them, and through the bindings they take the most code. The safe APIs designed around background workers, WAL, triggers, access methods and the like are for the next version. The designs in [05-postgres-api.md](05-postgres-api.md) are kept for it. Until then these are used through the generated bindings.
- **Compile-time features** beyond Postgres version: not now. That is for Blood to provide.
- **Tracking Blood's changes:** use what Blood 0.0.19 offers. Deal with later versions when they arrive.
- **Changing the shape of a type already stored in tables** is the extension author's responsibility. Aorta does not provide migration machinery.
- **SPI behaves as SPI does.** Aorta adds no visibility rules of its own. As in PL/pgSQL, how a function is declared decides what its queries see: those of a `volatile` function see everything written before them and may write, those of a `stable` or `immutable` one are read-only and see what the calling command sees.
- **Crossing between Postgres and Blood costs no more than it does in pgrx**: entering a function, leaving it, and calling a Postgres function that can raise an error. Safety is not traded for it. If it takes a change to Blood, we make one in the maintainer's fork.
- **Bindings cover what Postgres's headers declare, and the types those declarations refer to.** Nothing else is bound. A symbol that cannot be fully resolved is left out with a warning. This holds for any external library, with no list of known ones.
- **C is generated, and has no logic.** Aorta's generators write it; nobody maintains wrappers by hand. It is wrappers that pass a call on, entry points, and one small fixed helper that catches a Postgres error, because Blood cannot call `sigsetjmp`. Everything else is Blood. Cleanup after an error belongs to Postgres.
- **The binding generator learns Postgres's contracts from its source and gives them to Blood's compiler.** This is Aorta's main work. What owns, borrows, allocates, locks, fails or needs a transaction is inferred by program from the functions and their callers, and expressed as services, linear types, borrows and `fails`. People and AI agents decide only what cannot be inferred.
- **Misuse is caught at compile time, as much as Blood's types allow.** Aorta adds no runtime checks for it. What the types cannot catch is documented and is the programmer's responsibility. How a function may be used is settled by studying Postgres's own callers.
- **Aorta has no special knowledge of Postgres subsystems.** It generates bindings, connects C and Blood, and states the invariants it can work out. Subtransactions, locks, scans and the rest are ordinary bound functions with inferred types, not features of the runtime.
- **Handwritten API is limited to six things:** catching a Postgres error and raising it again; converting SQL values to Blood and back; memory contexts and how long a value lives; generating the extension's SQL; running queries through SPI; and settings. Everything else that Postgres offers, including hooks, workers and access methods, is reached through generated bindings with inferred types.
- **Use Blood's verification everywhere it applies**, in the framework, the generated bindings, the generators and the command-line tool. Prefer what the compiler proves. Where it cannot, check the design exhaustively in tests.
- **Two builds of a Postgres that aorta manages.** The default is for debugging: symbols, assertions, no optimization. `--release` uses an optimized one without assertions, on the same data directory.
- **`aorta package` never uses a Postgres that aorta built.** It requires one of the system.
- **pgrx's bugs are not kept.** Where Aorta follows pgrx, it follows the intent. A pgrx bug found on the way is fixed here, not copied for compatibility.
- **Not considered now:** Windows, `pg_upgrade` and dump testing, contributor and security policies, migration guides. This is development. The aim is a complete first implementation, not a release.
- Use judgment: protect against what Aorta itself introduces, and do not take on what belongs to Postgres or to the extension author.

C is not excluded by R10. Some is unavoidable, because catching a Postgres `ERROR` needs `sigsetjmp` in a C frame. All of it is generated except one small helper, and none of it holds logic.
