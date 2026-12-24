# Examples

Each is a complete extension with its tests. Its README says what it does, what it shows, and how to run and test it. Start at the top.

| Example | Shows |
|---|---|
| [`shop`](shop) | an enum, a composite type and a domain |
| [`words`](words) | functions that return sets |
| [`tags`](tags) | arrays, with strings and NULL in them |
| [`numbers`](numbers) | sets that make a row only when Postgres asks |
| [`prorate`](prorate) | `numeric`, ranges and dates |
| [`patch`](patch) | `jsonb`: read in place, compared, and made |
| [`stats`](stats) | aggregates, also in parallel and over windows |
| [`version`](version) | types of your own, with operators, casts and indexes |
| [`careful`](careful) | a hook |
| [`slow`](slow) | a hook around something, a setting, and notices |
| [`stamps`](stamps) | trigger functions, for tables and for events |
| [`squeeze`](squeeze) | `bytea`, and a function of Postgres that wants a pointer |
| [`skim`](skim) | a memory context of your own, and large values a piece at a time |
| [`survey`](survey) | queries from a function |
| [`bank`](bank) | a proof that two transactions at once do no harm, and the race itself as a test |
| [`attempt`](attempt) | errors that are caught, and subtransactions |
| [`hidden`](hidden) | rewriting a query, and walking its tree |
| [`announce`](announce) | what happens when a transaction ends, and `NOTIFY` |
| [`expire`](expire) | a background worker, with settings and a table of its own |
| [`hits`](hits) | shared memory, locks and atomics |
| [`changes`](changes) | an output plugin for logical decoding |
| [`given`](given) | a foreign data wrapper, for reading |
| [`bloodstore`](bloodstore) | all of it together: a map type like `hstore` |

To learn how one is made, follow [the tutorial](../docs/tutorial.md). To begin one of your own: `aorta new my_extension`.
