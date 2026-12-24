# attempt

Runs statements that may fail, and goes on with the next. What a failed one did is undone, and the rest of the transaction stays. Good for loading a file of statements of which some are bad.

```text
create table t (n int primary key);

select * from attempt_all(array['insert into t values (1), (2)', 'insert into t values (3), (1)', 'insert into t values (4)', 'drop table u']);
           statement           | sqlstate |                         message                         
-------------------------------+----------+---------------------------------------------------------
 insert into t values (1), (2) | 00000    | ok
 insert into t values (3), (1) | 23505    | duplicate key value violates unique constraint "t_pkey"
 insert into t values (4)      | 00000    | ok
 drop table u                  | 42P01    | table "u" does not exist

table t;
 n 
---
 1
 2
 4

select attempt('select 1/0');
     attempt      
------------------
 division by zero
```

The statements run with the rights of whoever calls the function.

## What it shows

About Aorta:

- **Errors of Postgres are values.** `try { .. } catch { e => .. }` gets the error of any statement, with its SQLSTATE and its message.
- **Any statement.** `cx.run` runs it, and gives an error as a value like any other call.
- **An error is over only when you say so.** After `catch`, Postgres still raises the original at the end of the function. `aorta.recover` says that it has been dealt with. If the user cancelled the statement, it refuses, and everything ends as it should.
- **Subtransactions.** Only one that is rolled back leaves the session as it was before the error, so never recover without. `BeginInternalSubTransaction` gives a `part`, which has to go to the function that keeps it or to the one that undoes it. Forgetting both does not compile, nor does calling both. The two need `pgsys.Raw`, because the end of a part also ends what was opened in it and is still open, such as a table, and no type says what that is. Here nothing is: `run` closes all that it opens.
- **What the types do not say.** A subtransaction changes the current memory context and the resource owner, and leaves it to its caller to put them back. `failure` does.

About [Blood](https://blood-lang.org):

- **`Option`.** `failure` returns the error, or `.None` if there was none. `match` makes you think of both.

## Before you start

You need `aorta` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
aorta init 18
```

## Run it

```sh
cd examples/attempt
aorta run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
aorta run -c "select attempt('select 1/0')"  # one statement, without psql
aorta run 17                                 # on another major, after `aorta init 17`
aorta stop                                   # stop the server
```

## Test it

```sh
aorta test
```

This runs the tests at the end of the source file, in a server that is made for the run and removed after it. The development server is not touched.

```sh
aorta test cancel     # only tests with "cancel" in their name
aorta test all        # on Postgres 15 to 19, after `aorta init all`
aorta test --release  # with the build that `aorta install` makes
```
