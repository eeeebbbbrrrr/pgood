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

- No Rust, anywhere. The command-line tool and generators are written in Blood. C only where Postgres needs a C frame or macro, generated where possible.
- One extension source tree supports several Postgres majors.
- No Postgres `ERROR` may `longjmp` across a live Blood frame.
- A Blood trap skips `defer`, so it is a last resort, never ordinary error handling.
- Extension authors can always reach raw Postgres pointers and functions. Safe APIs add to that access; they do not replace it.
- State the copy cost of every type conversion, in each direction.
- Say what is unsound or unsupported. Do not imply more safety than the design gives.
- pgrx is prior art, not a template. Never copy a pgrx bug, even for compatibility. Where its approach only makes sense in Rust, design for Blood instead. PGOOD uses the PostgreSQL License; anything copied from pgrx or Blood keeps its MIT notice.

## Commits

Small and focused, with an imperative subject that says what changed. Commit documents when they are coherent, not half-written.
