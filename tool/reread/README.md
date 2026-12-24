# reread

Lists the answers in `rules/reviewed.jsonl` that were read from other C code than a source tree of Postgres has. People and agents read a function once; the next minor version can change it. This runs when PGOOD is developed, for each new minor ([the steps](../../docs/plan/07-rules-and-pgapi.md#84-a-new-minor)).

```sh
cd tool && blood build reread.main --release -o reread.out
./reread.out ~/pg/18.7 ~/pg/19.0
./reread.out ~/pg/18.7 --accept PortalDrop
```

```text
18.7	SPI_finish	src/backend/executor/spi.c	SPI_finish	changed
```

A line has the version, the function with the answer, the file and the name that the answer gives as evidence, and `changed`, `never read` or `not there`. It exits with 1 if there is a line. The trees need not be built.

| Option | Does |
|---|---|
| `--accept FUNCTION` | Somebody has read the code of FUNCTION in these trees, and its answer holds for it. `all` accepts every function |
| `--answers FILE`, `--read FILE` | Other files than `../rules/reviewed.jsonl` and `../rules/read.txt` |

`rules/read.txt` has the digests; the format is described in [`read.blood`](../rules/src/read.blood). A digest covers every definition of the name in the file, as a function or a macro, without comments and white space. **It does not cover what the function calls**, unless the answer names that as evidence too.

A test of `tool/rules` fails if an answer has no digest. So after a new answer, run it with `--accept` on the trees that it was read from.

`blood test reread` has the tests.
