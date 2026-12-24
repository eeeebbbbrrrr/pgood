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
| [`macros.txt`](macros.txt) | macros, with the C type that they get as a function | by hand |

The answers are a file of their own, so that a new analysis never loses one. The plan has the design and the reasons: [07, sections 4 and 8](../docs/plan/07-rules-and-pgapi.md#8-how-the-rest-gets-written).

## Before you start

- **Source trees** of the newest minor of each major. Unpacked is enough to read. To infer, each has to be configured with `--enable-cassert`, built, and installed into a directory inside the tree.
- **The tools:** `cd tool && blood build analyze.main --release -o analyze.out && blood build reread.main --release -o reread.out`
- A scratch directory outside the repository, or one that git ignores. Work lists and drafts go there and are deleted at the end.
- Reading is for agents, many at once. Building, `git` and the import are for one: the coordinator, which is you.

## 1. Infer

Only if the source trees or `tool/analyze` changed. [Its README](../tool/analyze/README.md) has the command, and what to do for Linux and the Mac. `./analyze.out TREE --evidence NAME` prints what is known of one function and what each caller does with its result; `--why NAME` prints how it can raise an error.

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
- **For a new minor**, `./reread.out TREE..` lists the answers whose C code changed. It does not see changes in what a function calls, unless the answer names that as evidence. [The steps for a new minor](../docs/plan/07-rules-and-pgapi.md#84-a-new-minor) come first there.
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

Rarer words, for locks and for what begins and ends, are in [`reviewed.blood`](../tool/rules/src/reviewed.blood). An unknown word stops the import. `disputes` gives the reason why a claim of grade `proved` is wrong, in an answer that is not whole.

**`set` must be safe by itself.** The compiler reads only `set`, and people seldom read `documents`. If code that `set` accepts can read freed memory, free twice, or lose what must be given back, then the answer is wrong, even if a document warns of it. If the format has no word for the danger, the answer is `raw`. That is respectable, and one answer in eleven is.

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
5. All of `blood test` in `tool/`, then `pgood test -C tool/bindgen/tests` on every major. If something is no longer offered, the test of `names.txt` says so: **nothing may vanish**, `raw` and `bare` still offer it.
6. Read what came out: `pgood show NAME` for some of them. Would you know how to call it?

`./analyze.out --reviewed ../rules/reviewed.jsonl -o ../rules/contracts.jsonl` prints where answers and inference differ, one line for each claim that both make. Filter it: it prints some 100,000.

## 6. Sample

Pick 100 whole answers at random, from all and not only the new ones. A fresh agent refutes them as in step 4, and checks every one.

- **More than one in fifty unsafe:** the kinds that it found are read again, all of them.
- Else mend those kinds, and write the number and the date into [07, section 8](../docs/plan/07-rules-and-pgapi.md#8-how-the-rest-gets-written). Say how many were checked, and what is not covered.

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
