# bank

Moves money from one account to another, also when many do it at the same time. Tests try every order in which two transfers can happen, and show what goes wrong if the function does its steps in another order.

```text
insert into account values (1, 100), (2, 100);

select transfer(1, 2, 30);

select * from account order by id;
 id | balance 
----+---------
  1 |      70
  2 |     130

select transfer(1, 2, 100);
ERROR:  account 1 has too little money
DETAIL:  It has 70 cents, and the transfer is of 100.

select transfer(1, 1, 100);
ERROR:  account 1 cannot pay itself
```

## What is proved

`transfer` locks both accounts, the lower number first. Then it looks at the balance, takes the money, and gives it. [`model_tests.blood`](src/model_tests.blood) is a model of this: two transfers of 100 between two accounts that have 100 each, in the same direction, in opposite ones, or from an account to itself. Blood's package `verify` lets either of them do its next step at any moment. In all 69 states that this can lead to, three rules are true:

- No account is overdrawn.
- No money appears or disappears.
- Nobody waits for ever.

A model that finds nothing wrong may have a mistake itself. So it is also given three plans that look right, and has to find what is wrong with each:

| Plan | What happens |
|---|---|
| Look at the balance, then move the money, without a lock before | Both transfers see the same 100 and take it. The account ends at -100 |
| Lock only the payer's account, look, move | One transfer from 1 to 2 and one from 2 to 1: each has a lock that the other needs. Postgres ends one of them with `deadlock detected` |
| Lock both, look, write the balances that were computed from the look | A transfer from an account to itself writes 100 - 100, and then 100 + 100 over it. The money has doubled |

**What is not proved** is that the code does what the model does. That is for you to see: the steps in `transfer` are those of the first test, in the same order. The model also knows only two transfers, two accounts and one amount, and no crash. What it leaves out, the function refuses, or the tests in the server try.

In `repeatable read` and `serializable` a transaction may not see what was committed since it began, so a lock alone would not help. There Postgres refuses the second transfer with a serialization error (`40001`), and the program that asked has to try again. A test shows this too.

## What it shows

About PGOOD:

- **Queries from a function.** `cx.rows` locks both rows and reads them, and `cx.run` changes them. The values go in as arguments, not into the text.
- **A domain for the amount.** `cents` is a `bigint` above zero. SQL refuses a transfer of -5 before the function is called.
- **Tests with two sessions.** `@pg.test(isolated)` and `pgood.testing.session()` run the race itself: the second transfer waits for the first.
- **Errors with an SQLSTATE and a detail.** Each reason to refuse has its own.

About [Blood](https://blood-lang.org):

- **`verify`** tries every order. A test with two sessions tries the one that you thought of.
- **Types with a condition.** `Cents` is `i64 where self > 0`, so no code in the function has to ask whether the amount is negative.

## Before you start

You need `pgood` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
pgood init 18
```

## Run it

```sh
cd examples/bank
pgood run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
pgood run -c "select * from account"  # one statement, without psql
pgood run 17                          # on another major, after `pgood init 17`
pgood stop                            # stop the server
```

## Test it

```sh
pgood test
```

This runs the model without a server, and the tests at the end of `bank.blood`, marked `@pg.test`, in a server that is made for the run and removed after it. The development server is not touched.

```sh
pgood test proved     # only the proof
pgood test all        # on Postgres 15 to 19, after `pgood init all`
pgood test --release  # with the build that `pgood install` makes
```

To see a proof fail, move `.Look` in front of the locks in the first test.
