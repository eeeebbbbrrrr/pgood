# PGOOD

A framework and toolchain for writing PostgreSQL extensions in the Blood language.

**Status: M0, evidence.** The design in `docs/plan/` is complete, and work follows the milestones in `PLAN.md`, in order. M0 turns the experiments behind the design into a suite that anyone can rerun.

## Where things are

- `README.md`: what PGOOD is, for newcomers.
- `docs/plan/REQUIREMENTS.md`: what the maintainer asked for. Only the maintainer changes it.
- `docs/plan/PACKAGES.md`: one-page outline of every part of the project. Start here.
- `docs/plan/PROBES.md`: what has been compiled and run. `probes/` holds the programs.
- `docs/plan/`: the design. `PLAN.md` is the entry point; numbered files are subsystem specs, and `90-review.md` is the review and what was done about each finding.

Each decision lives in one document. Link to it instead of restating it. When a decision changes, update every document that depends on it in the same commit.

## This repository is public

- No local paths, usernames, hostnames, credentials or private project names, in files or commit messages.
- Cite Blood, Postgres and pgrx source as a repository-relative path plus a symbol, with the commit or version stated once per document.
- Search the staged diff for local paths before every commit.

## Claims about Blood

Blood is pre-alpha and changes quickly. Its guides can lag its compiler; the compiler source wins.

- Mark a claim about Blood's behavior **VERIFIED** (with the source that shows it) or **ASSUMED**.
- "Verified" from reading source is not the same as run. Say which.
- Every assumption the design relies on has a probe: an ID, the smallest program that settles it, the expected result, and the fallback if it fails.
- Never record a probe as passed unless it was compiled and run. Record the Blood version used.

## Probes

- `probes/run` runs all of them. `probes/README.md` says how to write one.
- A probe shows that something works and, wherever that is possible, has a control that shows the failure it guards against.
- If a probe contradicts the plan, fix the plan in the same commit.

## Design rules

- **The main work is teaching Blood's compiler Postgres's rules.** The generator infers how each Postgres function must be used from its source and callers, and states it with services, linear types, borrows, `Option` and `fails`. Write a rule by hand only for what cannot be inferred.
- **Catch misuse at compile time. Add no runtime checks for it**, in C or in Blood. What the types cannot catch gets one sentence of documentation; it is the programmer's decision.
- **Use Blood's verification** (RAN on 0.0.19):
  - A refined type, `type Attr = u32 where self >= 1 && self <= 1600`, is proved at compile time for unsigned ranges: a plain `u32` is refused until the code has tested it. Prefer this for ranges.
  - `requires` and `ensures` are not proof. The compiler refuses only a literal that breaks them; anything else compiles and traps when it runs. Do not use them to catch misuse by an extension author.
  - Our own protocols and state machines (crossing between C and Blood, server instances, ports, installs) get a model in their tests with Blood's `verify` package, which tries every reachable state, and a broken variant that it must catch.
  - Parsers, codecs and conversions get `verify.property` or `verify.compare` tests. Those sample; they do not prove.
- **No special knowledge of Postgres subsystems** in the core. If the runtime names one, such as subtransactions, it belongs in the generated bindings instead.
- **Handwritten API covers four things only:** errors, SQL value conversion, memory contexts, and SQL generation. Anything else is generated. If a generated binding is awkward to use, improve the generator; do not write a wrapper.
- **No logic in C.** Only generated wrappers, generated entry points, and one small helper that catches a Postgres error. If a fix seems to need special-case C, the design is wrong.
- **Cleanup after an error belongs to Postgres.** Do not repair Postgres's state.
- Bind only what Postgres's headers declare or refer to. No lists of external libraries.
- No Rust, anywhere. The command-line tool and generators are written in Blood.
- One extension source tree supports several Postgres majors.
- No Postgres `ERROR` may `longjmp` across a live Blood frame.
- A Blood trap skips `defer`, so it is a last resort, never ordinary error handling.
- Extension authors can always reach raw Postgres pointers and functions. Safe APIs add to that access; they do not replace it.
- State the copy cost of every type conversion, in each direction.
- Say what is unsound or unsupported. Do not imply more safety than the design gives.
- pgrx is prior art, not a template. Never copy a pgrx bug, even for compatibility. Where its approach only makes sense in Rust, design for Blood instead. PGOOD uses the PostgreSQL License; anything copied from pgrx or Blood keeps its MIT notice.

## Commits

Small and focused, with an imperative subject that says what changed. Commit documents when they are coherent, not half-written.
