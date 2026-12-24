# Aorta

A framework and toolchain for writing PostgreSQL extensions in the Blood language.

**Status: the tool works, and nothing is released yet.** Safe APIs for queries, settings and memory are there. For background workers, WAL, shared memory and access methods there are the generated bindings, and safe APIs around them come next.

## Where things are

- [`docs/README.md`](docs/README.md): every document, with what it answers.
- `tool/`: the command-line tools, in Blood. `tool/cli` is the command that authors use ([how to build and test it](tool/cli/README.md)); `tool/bindgen` generates bindings; `tool/macros` finds the types of its macros; `tool/analyze` infers how Postgres functions must be used; `tool/reread` lists the reviewed rules whose C code a new minor version changed.
- `rules/`: how each Postgres function must be used. [`rules/SKILL.md`](rules/SKILL.md) is the process for reading more of them, for a new version of Postgres, and for a rule that is wrong.
- `runtime/aorta`: the handwritten part of every extension. `runtime/testing` is added to test builds only, and `runtime/tests` is the project that tests the runtime.
- `templates/`: what `aorta new` writes, with an `AGENTS.md` for the author's project.
- `docs/tutorial.md` is run from its text by `tool/tutorial/try`, on Linux after an installation from source. After a change to it or to what `aorta` prints, run `tool/tutorial/run` as well.

Each decision lives in one document. Link to it instead of restating it. When a decision changes, update every document that depends on it in the same commit.

## This repository is public

- No local paths, usernames, hostnames, credentials or private project names, in files or commit messages.
- Cite Blood, Postgres and pgrx source as a repository-relative path plus a symbol, with the commit or version stated once per document.
- Search the staged diff for local paths before every commit.

## Claims about Blood

Blood is pre-alpha and changes quickly. Its guides can lag its compiler; the compiler source wins.

- Mark a claim about Blood's behavior **VERIFIED** (with the source that shows it) or **ASSUMED**.
- "Verified" from reading source is not the same as run. Say which.
- Settle every assumption that the code relies on with a probe before building on it.
- Never record a probe as passed unless it was compiled and run. Record the Blood version used.

## Testing

- **Test the code we write, and only that.** Blood, Linux and macOS are trusted. Do not test Blood itself.
- The command-line tool, the bindings generator and the analyzer have ordinary Blood tests: `test "..." { }` in `*_tests.blood` beside the code, run with `blood test` in `tool/`. Prefer small inputs and in-memory services to real files and servers.
- What needs a real server is tested with `aorta test`: the runtime in `runtime/tests`, the bindings of each major in `tool/bindgen/tests`. Aorta is its own first user.
- **Nothing runs on GitHub.** No workflows, no Actions, not for releases either. Tests run on our own machines; Linux with `tool/linux/run`.
- **Test on the newest minor of each major.** Old ones hide errors: a crash in Aorta showed only from 18.7 on. `aorta doctor` says when a newer one is out. Checkouts on one machine share installs, each with its own registry:

  ```sh
  AORTA_HOME=/shared/postgres aorta pg install all        # once, and again for each new minor: builds what is missing
  aorta init /shared/postgres/pg/*/*/bin/pg_config        # in each checkout, with its own AORTA_HOME
  ```

  Keep one minor for each major there (`aorta pg remove 18.6`), or `init` takes the last that it is given.
- `tool/testing/live` runs a built `aorta` on a project that goes wrong. Run it after a change to the runner.
- **Every block of Blood in `docs/` compiles**, also in `README.md`. After a change, run `src/docs_tests.blood` there: its first comment says how to complete a block with code that readers do not see. `docs/reference.md` is made by `aorta show aorta`.
- `AORTA_FAULTS=postgres:40 aorta test -C runtime/tests 18`, and the same with `blood:40`, make allocations fail one at a time. Run both after a change to how errors, memory or calls work. Without the number they try nearly all, in half an hour.
- Setup is shared. No test compiles the generator, generates bindings or starts a server for itself unless that is what it tests.

## Probes

- A probe is a throwaway program that answers a question about how something works. Write one whenever reading is not enough.
- Record the answer in the document that needs it, with the Blood version, then delete the probe. Never collect probes or rerun them.
- If a probe contradicts a document, fix the document in the same commit.
- Product code never lives with probes. A probe lives in a scratch directory, never in the repository; its finding goes into a document or a comment.

## Design rules

- **The main work is teaching Blood's compiler Postgres's rules.** The generator infers how each Postgres function must be used from its source and callers, and states it with services, linear types, borrows, `Option` and `fails`. Write a rule by hand only for what cannot be inferred.
- **Catch misuse at compile time. Add no runtime checks for it**, in C or in Blood. What the types cannot catch gets one sentence of documentation; it is the programmer's decision.
- **Use Blood's verification** (RAN on 0.0.19):
  - A refined type, `type Attr = u32 where self >= 1 && self <= 1600`, is proved at compile time for unsigned ranges: a plain `u32` is refused until the code has tested it. Prefer this for ranges.
  - `requires` and `ensures` are not proof. The compiler refuses only a literal that breaks them; anything else compiles and traps when it runs. Do not use them to catch misuse by an extension author.
  - Our own protocols and state machines (crossing between C and Blood, server instances, ports, installs) get a model in their tests with Blood's `verify` package, which tries every reachable state, and a broken variant that it must catch.
  - Parsers, codecs and conversions get `verify.property` or `verify.compare` tests. Those sample; they do not prove.
- **No special knowledge of Postgres subsystems** in the core. If the runtime names one, such as subtransactions, it belongs in the generated bindings instead.
- **Handwritten API covers six things only:** errors, SQL value conversion, memory contexts, SQL generation, queries through SPI, and settings. Anything else is generated. If a generated binding is awkward to use, improve the generator; do not write a wrapper.
- **No logic in C.** Only generated wrappers, generated entry points, and one small helper that catches a Postgres error. If a fix seems to need special-case C, the design is wrong.
- **Cleanup after an error belongs to Postgres.** Do not repair Postgres's state.
- Bind only what Postgres's headers declare or refer to. No lists of external libraries.
- **Installing is one command, and everything is in `~/.aorta`.** Aorta changes nothing else on a user's machine.
- **We give out source, never programs.** `install.sh` builds all of it on the user's machine. The one program that it gets is the official Blood release that compiles our fork, by its checksum.
- No Rust, anywhere. The command-line tool and generators are written in Blood.
- One extension source tree supports several Postgres majors.
- No Postgres `ERROR` may `longjmp` across a live Blood frame.
- A Blood trap skips `defer`, so it is a last resort, never ordinary error handling.
- Extension authors can always reach raw Postgres pointers and functions. Safe APIs add to that access; they do not replace it.
- State the copy cost of every type conversion, in each direction.
- Say what is unsound or unsupported. Do not imply more safety than the design gives.
- pgrx is prior art, not a template. Never copy a pgrx bug, even for compatibility. Where its approach only makes sense in Rust, design for Blood instead. Aorta uses the PostgreSQL License; anything copied from pgrx or Blood keeps its MIT notice.

## Examples

Every example has a `README.md`, and is in the table of [`examples/README.md`](examples/README.md). All have the same sections in the same words: what it does, with SQL and its real output; **What it shows** (about Aorta, about Blood); **Before you start**; **Run it**; **Test it**. Copy one that exists, and run each command that you write down.

## Commits

Small and focused, with an imperative subject that says what changed. Commit documents when they are coherent, not half-written.
