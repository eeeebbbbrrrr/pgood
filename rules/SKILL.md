---
name: postgres-rules
description: Find out from Postgres's C source how each of its functions and macros must be used, and keep rules/reviewed.jsonl right. Use it for a new major or minor version of Postgres, for functions whose rules are only inferred, when a rule in pgapi turns out to be wrong or too strict, and to measure how many are wrong.
---

# How the rules get written

A rule says who owns what a Postgres function returns, what that points into, what may be NULL, and what must be true before the call. `bindgen` turns it into a Blood type, and the compiler refuses code that breaks it. **So a wrong rule lets an extension crash the server, and one that is too strict refuses good code.**

The work is a loop. The analyzer drafts, one agent reads, another tries to prove it wrong, tests decide, a random sample says how good the result is.

```text
infer -> pick -> read -> refute -> import and test -> sample -> repair the analyzer
  ^                                                                     |
  +---------------------------------------------------------------------+
```

**Do not skip the second reader or the sample.** This is what they found so far:

| Rules | Checked | Wrong |
|---|---|---|
| Inferred only, picked at random | 50 | 18 unsafe |
| Read by one agent | 524 | 20, of which 18 unsafe |
| Read, refuted and corrected | 100 | 2 unsafe, 2 with a wrong sentence |

## The files

| File | What it has | Who writes it |
|---|---|---|
| [`contracts.jsonl`](contracts.jsonl) | what was inferred, one line for each function and group of majors | `tool/analyze`, never by hand |
| [`reviewed.jsonl`](reviewed.jsonl) | the answers of readers. One with `"whole": true` replaces what was inferred | this loop |
| [`read.txt`](read.txt) | a digest of the C code that each answer was read from | `tool/reread --accept` |
| [`macros.txt`](macros.txt) | macros, with the C type that they get as a function. `quiet`: cannot raise an error. `&`: the macro changes that argument | `tool/macros`, never by hand |
| [`instead.txt`](instead.txt) | what to write in Blood for a macro that cannot be a function; `aorta show` prints it | by hand |
| [`since.txt`](since.txt) | the symbols that each minor added to the server | `tool/linux/since` |
| [`core.txt`](core.txt) | the few macros and functions that the runtime itself needs | by hand |

The answers are a file of their own, so that a new analysis never loses one. Nothing joins the two on disk: `bindgen` reads both.

- **An answer with `whole` replaces what was inferred.** Only what was inferred about locks, and about what a call begins or ends, stays until the answer says something about it.
- **An answer without `whole` fills only what is open**, or allows less. Else what is inferred counts. Write whole answers; the others are older.
- **An answer counts for its majors and for its `c_type`.** If a new major changes the type, the function is open again.
- **One source has to compile with every major.** Where the C type is the same, all majors get the strictest of what holds in any. They differ only if two whole answers, for different majors, say so.

## What an inferred contract looks like

The first line of `contracts.jsonl` has the versions that were read and the numbers of the lock modes. Then there is a line for each function, and after them one for each callback.

```json
{"majors":[17,18,19],"function":"heap_copytuple","header":"access/htup_details.h","c_type":"HeapTuple (HeapTuple)",
 "result":"allocated","result_grade":"proved","null":"maybe","null_grade":"proved","state":"anytime","state_grade":"shown",
 "throws":"indirect","params":[{"name":"tuple","null":"maybe","null_grade":"shown"}]}
```

| Grade | Means |
|---|---|
| `proved` | it follows from the source |
| `shown` | most callers in core do it. It can be wrong |
| `strict` | nothing is known, so this is the choice that can only refuse good code |

- `open` lists questions. One about NULL, or about what the result is part of, keeps the function out of `pgapi`. `notes` lists questions that do not; they stand above the function as `OPEN`.
- `throws` is `no` only if no path leads to a jump, a function pointer or an unknown function. A mere `WARNING` counts as an error. No answer can change it, and none has to.
- `since` and `until` name the minor that added or dropped what the caller links to.
- **A line with nothing open is still not the whole contract.** What few callers show is missed, and nothing says so.
- Callbacks have lines of their own, by hook, struct member or parameter: whether one is required, what Postgres does without it, whether it may raise an error, and what its arguments are worth. They are inferred only. `reviewed.jsonl` has no form for them, so a mistake there is mended in the analyzer.
- Every key is explained where it is defined, in `tool/rules/src/contract.blood`.

## What a rule becomes in Blood

| The rule says | An author gets |
|---|---|
| `owned`, with `release` | a linear value. The code compiles only if it is given to one of those functions, once |
| `allocated` | a view that cannot outlive the memory context, which becomes a parameter |
| `borrowed`, `same` | a view that cannot outlive the arguments in `from` |
| `maybe` | `Option`. With `never`, the plain type |
| `kept` in an argument or the result | that one now borrows the argument, so the compiler refuses to end the argument first |
| `kept` in `session` | `pgapi.Lasting<T>`: it must last as long as the backend, and only `pgsys.Raw` can claim that |
| `ends` | `move`: the argument is gone after the call |
| `changes` | `mut` of an `Exclusive<T>`, so earlier results from it can no longer be used |
| `transaction`, `snapshot` | the function needs the service `Transaction`; with `anytime` it needs `Backend` |
| a lock in `needs` | the argument has to be the guard that locking it gave |
| `raw` | the function stays in `pgapi`, needs `pgsys.Raw`, and gives bare addresses. Its comment has the reason |
| `documents` | sentences in the comment, which also says whether the rule was read or inferred |

**No check at run time comes from a rule.** What no type can say is a sentence.

## Before you start

- **Source trees** of the newest minor of each major. Unpacked is enough to read. To infer, each has to be configured with `--enable-cassert`, built, and installed into a directory inside the tree.
- **The tools:** `cd tool && blood build analyze.main --release -o analyze.out && blood build reread.main --release -o reread.out`
- A scratch directory outside the repository, or one that git ignores. Work lists and drafts go there and are deleted at the end.
- Reading is for agents, many at once. Building, `git` and the import are for one: the coordinator, which is you.

## 1. Infer

Only if the source trees or `tool/analyze` changed. Name all majors at once, since they settle each other's guesses, and of two minors the older first. In `tool/`:

```sh
./analyze.out /pg/{15.19,15.20,16.15,16.16,17.11,17.12,18.6,18.7,19rc1,19.0} --macros ../rules/macros.txt -o ../rules/contracts.jsonl
./analyze.out /pg/18.7 --why table_open --evidence table_open
```

- **Linux and the Mac differ.** Run it on Linux first, on trees that were built there. Then run it on the Mac with `--also` and the file from Linux: what comes out holds on both, and each function about which they differ gets a line.
- `--evidence NAME` prints what is known of a function and what each caller does with its result. `--why NAME` prints how it can raise an error.
- `--check` holds every claim against every call in core and contrib. **Core is a large body of correct programs, so a claim that core breaks is wrong**, or costs authors a needless test.
- It exits with 1 if a file could not be read, and names it. The same trees and compiler give the same bytes. Five majors take a few minutes and 3 GB.
- **If the headers changed**, make the macros first: `blood build macros.main --release -o macros.out`, then `./macros.out` with one tree for each major and `-o ../rules/macros.txt`. `--left` lists macros that extensions use and that have neither a type nor a line in `instead.txt`.

## 2. Pick what to read

**What the extensions of Postgres itself call comes first**, since other extensions call the same. This lists what they name in their source and nobody has read, for one major. Run it in the repository, in `bash`, with `TREE` as an absolute path. It leaves three files that you delete.

```sh
export LC_ALL=C TREE=/path/to/postgresql-18.7 MAJOR=18
(cd "$TREE" && grep -rhoE --include='*.[chly]' '[A-Za-z_][A-Za-z0-9_]*[[:space:]]*\(' contrib src/pl src/test/modules) | tr -d ' \t(' | sort -u > named.txt
jq -r --argjson m "$MAJOR" 'select(.function and (.majors | index($m))) | .function' rules/contracts.jsonl | sort -u > known.txt
jq -r --argjson m "$MAJOR" 'select(.whole and (.majors | index($m))) | .function' rules/reviewed.jsonl | sort -u > read.txt
comm -12 named.txt known.txt | comm -23 - read.txt
```

- A name that is only in a comment is listed too. For 18.7 those are the only two left, `P_LEFTMOST` and `equalTupleDescs`.
- Do not take the list from `nm` on the built libraries. It has what macros call for them, such as `errstart` for `ereport`, which authors do not call by name.
- **For a new minor**, `./reread.out TREE..` lists the answers whose C code changed. It does not see changes in what a function calls, unless the answer names that as evidence. [The steps for a new minor](#a-new-minor-of-postgres) come first there.
- **For a rule that turned out to be wrong**, take its siblings too: what has the same shape, or ends the same thing.

Make work files of 50 to 130 functions. Each line has the name, the majors, the C type and the inferred contract. For macros add the C definition in each major. Keep a header, or what works on one kind of object, in one file: siblings must get the same answer.

## 3. Read

One agent for each work file, all at once. It gets the format below, the paths of the sources and of its work file, and this brief:

> You write the contracts of Postgres C functions that decide what a compiler refuses in extensions. Decide each from the C source. What was inferred may be wrong in any claim, whatever its grade says.
>
> Read the function, what it calls as far as the pointers go, and its callers in core and contrib, in every major that the line names. Follow each pointer to where its memory is, and to everything that can free, move or overwrite it. Answer everything about the function: what you do not mention does not happen.
>
> What callers in core do decides, not what a comment seems to allow. The answer must be right for every call that the signature permits. If it depends on an argument, take the strictest that is always right, else `raw`. If majors differ, write a line for each group of majors. If minors of a major differ, take what is safe on both. Too strict is wrong as well: ordinary correct use in contrib must be accepted.
>
> If you cannot establish an answer, write `{"function": .., "majors": .., "unknown": "what is missing"}`. That is a good result, and a guess is not.
>
> Append to your answer file as you go. At the end check that it is valid JSON lines and covers every line of work. Return the counts, and the kinds of C code that misled the inference, with an example of each. Read only: change nothing else, run no builds, use no git, contact nothing outside. No local path in any answer.

**What misled the analyzer and readers before.** Give this list to both agents:

| In C | Easily missed |
|---|---|
| `enlargeStringInfo`, `repalloc`, `ExecClearTuple`, `memmove` on a page, a context reset, also deep in a callee | `changes`: an earlier result now points at freed memory |
| `MemoryContextSwitchTo(x->cxt)`, or a context that is passed down | the result belongs to `x`, not to the current context |
| A pointer stored in a field, in a list, beside a callback, or by a shallow copy | `kept`. Numbers and Oids are not kept |
| Something new in the current context, stored in an argument's object | `"kept": {"(the context)": ["param"]}` |
| A static buffer that the next call fills again | `raw`. `static` is for what never changes and is never freed |
| A flag or another value decides who frees | `raw` |
| A lock, pin or count handed out without a result that stands for it | `raw` |
| NULL that is stored now and followed later, or excluded only by an `Assert` | `never`. Released servers have no assertions |
| NULL whose only effect is an error | `never` |
| An end of a transaction, a parent or a cache that frees it too, in normal operation | not plain `owned` |

## The format of an answer

One line of JSON. This is a real one:

```json
{"function": "RelationGetRelationName", "majors": [15, 16, 17, 18, 19], "c_type": "char * (Relation)",
 "set": {"result": "borrowed", "from": ["relation"], "result_null": "never", "null": {"relation": "never"}, "state": "anytime"},
 "documents": ["Copy the name to keep it after the relation is closed."],
 "evidence": [{"file": "src/include/utils/rel.h", "symbol": "RelationGetRelationName"}], "whole": true}
```

`c_type` is exactly that of `contracts.jsonl` for those majors. `evidence` names each place that the answer depends on, also in callees, because `reread` watches only those. `documents` has at most a few short sentences that an author must know and no type says.

| In `set` | Values |
|---|---|
| `result` | `void`, `value` (nothing to follow), `allocated` (new, in the current memory context), `borrowed`, `static`, `same` (the argument itself), `owned` |
| `from` | for `borrowed` and `same`: the parameters that must outlive the result. `"(the context)"` is the current memory context |
| `release` | for `owned`: the functions that end it |
| `result_null`, `null` | `never` or `maybe`, for a pointer result and for **every** pointer parameter |
| `kept` | who still points at an argument afterwards: `{"param": ["result"]}`, `["session"]`, `["(the context)"]` or another parameter |
| `ends` | `{"param": "yes"}`: the call frees, closes or takes it over |
| `changes` | the parameters of which an earlier result may dangle or be overwritten after this call |
| `state` | `anytime`, `transaction` or `snapshot` |
| `bare` | why no statement about the result is right. The caller gets a bare address |
| `raw` | why no single statement about the call is right. The caller needs `pgsys.Raw` and answers for it |

`ends` has two more words. `"alone"`: the call does to its argument what the usual end of such memory does and no more, as `SPI_freetuple` is `heap_freetuple`. `"sometimes"` counts as `"yes"`.

**Rare words**, for locks and for what begins and ends without a result that stands for it:

| In `set` | Says | Example |
|---|---|---|
| `switches` | an argument turns a lock on and off: the locked parameter, the parameter that says how, then the constants from off to strongest | `LockBuffer`: `["buffer", "mode", "0 BUFFER_LOCK_UNLOCK", "1 BUFFER_LOCK_SHARE", "2 BUFFER_LOCK_EXCLUSIVE"]` |
| `locks` | what is locked after the call, and how. If the function gives a truth value, only when that is true | `ConditionalLockBuffer`: `"buffer LockBuffer 2 BUFFER_LOCK_EXCLUSIVE"` |
| `needs` | by parameter, the lock that the caller must hold. `"no"` for none | `MarkBufferDirtyHint`: `{"buffer": "LockBuffer 1 BUFFER_LOCK_SHARE"}` |
| `begins`, `ended_by` | the call begins something, which gets this name, and these functions end it. `begins_if`: only if the answer is that | `StartTransactionCommand`: `"StartedTransaction"`, `["CommitTransactionCommand", "AbortCurrentTransaction"]` |
| `finishes` | the call ends the thing of that name | `CommitTransactionCommand`: `"StartedTransaction"` |
| `during` | the thing must have been begun and not ended. `kept` can name it as a place | `XLogRegisterBufData`: `"XLogInsert"`, with `"kept": {"data": ["XLogInsert"]}` |
| `after_error` | for an ending, while an error waits: `"runs"`, callers do it then, or `"skipped"`, the abort does it | `CommitTransactionCommand`: `"skipped"` |
| `if_it_fails` | `"back"`: if this ending fails, callers end the thing in another way, so it is handed back | `CommitTransactionCommand`: `"back"` |
| `remember` | what else refers to a parameter or to the `result`. It becomes a sentence, not a type | `CreateExprContext`: `{"result": ["estate"]}` |

The numbers of a lock differ between majors: exclusive is 2 before 19 and 3 from 19 on, so such a function has two answers.

**What stops the import:** an unknown word or parameter, `owned` without `release`, `borrowed` or `same` without `from`, and `raw` or `bare` together with `result`, `kept` or `ends`. In an answer that is not whole, a contradiction to a `proved` claim stops it too, unless `disputes` says why the claim is wrong.

**`set` must be safe by itself.** The compiler reads only `set`, and people seldom read `documents`. If code that `set` accepts can read freed memory, free twice, or lose what must be given back, then the answer is wrong, even if a document warns of it. If the format has no word for the danger, the answer is `raw`. That is respectable, and one answer in eleven is.

### Hard cases, decided before

Decided by reading every caller in core and contrib of five majors.

| Case | Answer | Learned from |
|---|---|---|
| A comment allows a use that no caller has | it is not in the rule | `ReadBufferExtended` with a zeroing mode |
| An output is right only for some answers, or a flag says how to read it | say it in `documents`, else `raw` | `index_getnext_slot` and `xs_recheck` |
| Two arguments must belong together | a sentence in `documents` | `index_insert`: one `IndexInfo` for two indexes puts the entry into the wrong one |
| A struct caches something. Look for members named `*Cache` or `*State`, and for `void *` | it borrows what filled the cache: `kept` | `BuildIndexInfo`; `FormIndexDatum` and its `EState` |
| An argument changes who owns or locks the result | `raw`, or the strictest that is always right | `ReadBufferExtended` with `RBM_ZERO_AND_LOCK` |
| An argument comes back changed or moved | the old one ends: `ends`, and the result takes its place | `lappend`, `bms_add_member` |
| A flat copy, by `memcpy` or member by member | it still points where the original did: `from` | a copied struct with pointers |
| SQL or the end of the transaction can end it by name | `raw` | a portal that an extension still holds |
| The usual end gives back memory only, but the thing also holds a relation or a pin | `release` names the function that undoes all of it | `RelationGetIndexScan` ends with `IndexScanEnd`, not `index_endscan` |
| The call gives back what the caller still holds elsewhere | `raw` | `CommitTransactionCommand` |
| Majors need locks of different strength | an answer for each group of majors | `MarkBufferDirtyHint`: a share lock is enough before 19 |
| "Must" or "should" in a comment, or an `Assert`, that no word here can say | one sentence in `documents` | catalog reads under a buffer lock |

**What no type catches.** These compile, so each is a sentence for the functions that it concerns: locking a page of a table and then scanning that table; locking one page through two pins; holding an LWLock or a page lock across SPI or a subtransaction that fails; moving a scan inside a subtransaction that is younger than the scan; `InvalidBlockNumber`, which adds a block; values that do not fit the row type of the relation.

## 4. Refute

A second agent, that did not read these functions, gets the answers and the sources but **not the first agent's reasoning**:

> You are the second reader. Try to refute each answer: find a caller that obeys it and still goes wrong. Neither excuse nor invent errors.
>
> `unsafe`: code that the answer accepts can read freed or overwritten memory, free twice, free what it must not, crash on a NULL that it allows, or lose what must be given back. A danger to memory that only `documents` states is still unsafe. An unchecked index or the wrong member of a union is a matter for `documents`. `too_strict`: safe, but it refuses what callers in core and contrib rightly do. `wording`: only a sentence or the evidence is wrong.
>
> For each answer that is not right write its kind, why with file and symbol, and the complete corrected line. Check every function you were given, and say which you did not.

- Refute every answer that pins, locks, allocates, returns a pointer, or keeps or ends an argument. Plain arithmetic and tests of flags need no second reader.
- If the two disagree, read the C yourself, or give it to a third that studies every caller. Do not vote.
- **Mend by kind, not one by one.** Look for the same mistake in the siblings of each function that was wrong.

## 5. Import and test

1. Put the new lines into `reviewed.jsonl`, in place of the old ones for the same function and majors. The file is sorted by function.
2. `./reread.out TREE.. --accept NAME` for each function that was read, on the trees that it was read from. **Never `--accept all` for what nobody read.**
3. In `tool/`: `blood test rules`. It refuses unknown words, a wrong `c_type`, and answers without a digest.
4. For a mistake that would have been dangerous, add a program that must not compile to [`refused.blood`](../tool/bindgen/tests/programs/refused.blood), and correct code that must to `accepted.blood`. Watch the new one fail with the old rule first.
5. All of `blood test` in `tool/`, then `aorta test -C tool/bindgen/tests` on every major. If something is no longer offered, the test of `names.txt` says so: **nothing may vanish**, `raw` and `bare` still offer it.
6. Read what came out: `aorta show NAME` for some of them. Would you know how to call it?

`./analyze.out --reviewed ../rules/reviewed.jsonl -o ../rules/contracts.jsonl` prints where answers and inference differ, one line for each claim that both make. Filter it: it prints some 100,000.

## 6. Sample

Pick 100 whole answers at random, from all and not only the new ones. A fresh agent refutes them as in step 4, and checks every one.

- **More than one in fifty unsafe:** the kinds that it found are read again, all of them.
- **Else** mend those kinds, and write the number and the date into the message of the commit. Say how many were checked, and what is not covered.

## 7. Repair the analyzer

Most functions will never be read, so what the readers learned has to reach the rest.

1. Sort the differences by claim, and take the kind that is most frequent and dangerous.
2. Hold back a third of the answers and do not look at them. Repair the analyzer with the others, and report how it does on that third. Else you measure your own memory.
3. Add the pattern to the small server in `tool/analyze/corpus`, with its contract.
4. When in doubt the analyzer must say less. A question left open is better than a guess.

Then infer again, and begin at step 1.

## Done means

- No function on the list is without a whole answer, or it has an `unknown` that says what is missing.
- Each answer that touches memory was refuted by someone who did not write it.
- The tests pass on every major, on Linux and the Mac, and nothing that `pgapi` offered has vanished.
- The error rate of a random sample is written down.
- Scratch files, work lists and containers are gone, and no answer has a local path in it.

## A new minor of Postgres

There is one every three months, and it changes what functions do. **A contract holds for the older and the newer minor of its major**, because an extension that was built with 18.6 also runs on 18.7. Where the two differ, the contract says what is safe on both. An answer is written for both, and its documents say "newer minors".

1. Unpack the source of each new minor. `reread TREE..` lists what changed. It needs no build and takes a second.
2. Read both versions of each function on the list. Change its answer so that it holds for both, let a second reader try to refute that, and then run `reread TREE.. --accept FUNCTION`.
3. Configure each tree with assertions, build it, and install it into a directory inside the tree. Run `analyze` on the trees of the minors that the contracts name now and on the new ones, the older first (step 1 above). It prints a line for each function about which two minors differ. Keep the trees of the earlier minors in the list, since the contracts are made anew from all of them.
4. Add the symbols of the new minors: `tool/linux/since 18.7 18.8 >> rules/since.txt`. It needs Docker. An extension that uses a symbol which a minor added does not load on an older one, and `aorta package` says so.
5. Compare the headers for changed signatures, and for macros that have become functions. Then run the tests of `tool/bindgen/tests` with the old installs and with the new ones, and the complete tests once with each.

A release candidate makes no promise about its binary interface: an extension that was built for one is built again for the release.

## A new major of Postgres

Between 145 and 432 declarations change with each major, and many more functions change inside.

1. Add the major to `majors()` in `tool/postgres/src/releases.blood`, and to `versions` in `tool/bindgen/tests/aorta.toml` and `runtime/tests/aorta.toml`. Put the first line of the major, its `.0`, into `since.txt`: `tool/linux/since 20.0 >> rules/since.txt`.
2. Make `macros.txt` and `contracts.jsonl` anew, with the new tree beside all the others (step 1 above).
3. **For a function with the same `c_type`**, run `reread` with the new tree. If the code is the same, add the major to the `majors` of the answer, and accept it for that tree. If it changed, read it again as for a new minor. If it now behaves differently, give the new major an answer of its own.
4. **For a new function, or a changed `c_type`**, there is no answer. Pick those that core's own extensions call (step 2 above), and go through the whole loop with them.
5. Read what is `open` for the new major only. A sign that only one major shows is often an accident of who calls what there.
6. Run the tests of `tool/bindgen/tests` on every major. The test of `names.txt` lists what is gone and what is new. A name may go only if Postgres dropped it, or if its rule is known to be false. `WRITE_NAMES=1` then brings the list up to date, and the diff shows each name that went.
