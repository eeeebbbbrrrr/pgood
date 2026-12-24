# shop

Orders that go through a few states, have lines, and can get a discount. Its enum, composite type and domain are written once, in Blood, and exist in SQL too.

```text
select next_state('paid'), open_states();
 next_state | open_states 
------------+-------------
 on its way | {open,paid}

select total(array[one('tea', 2.5), ('cup', 4, 1.0, null)::order_line], 10);
 total 
-------
  5.85

select total('{}', 101);
ERROR:  value for domain percent violates check constraint "percent_check"
```

## What it shows

About Aorta:

- **SQL types from Blood types.** `@pg.enum`, `@pg.composite` and `@pg.domain` make the SQL type and convert values in both directions, also in arrays.
- **NULL is `Option`.** `next_state` returns `Option<OrderState>`, and `.None` is NULL. Where no parameter is an `Option`, Postgres does not call the function for a NULL, and the result is NULL. A NULL in an array or a field that has no `Option` is an error.
- **Types may grow.** Fields are found by name, so `ALTER TYPE .. ADD ATTRIBUTE` does not break the functions.

About [Blood](https://blood-lang.org):

- **`match` covers every case.** Add a state to the enum, and the compiler shows each place that has to handle it.
- **Types with a condition.** `Percent` is `i32 where self >= 0 && self <= 100`. A plain `i32` is not accepted as one: `Percent(n)` checks it first. In SQL, the domain does.
- **Borrowed arguments.** `note: view str` is the text where Postgres has it, not a copy. `total` gets a list of `OrderLine` values that is made for the call, but the texts in them stay where they are, too.

## Before you start

You need `aorta` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
aorta init 18
```

## Run it

```sh
cd examples/shop
aorta run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
aorta run -c "select next_state('paid')"  # one statement, without psql
aorta run 17                              # on another major, after `aorta init 17`
aorta stop                                # stop the server
```

## Test it

```sh
aorta test
```

This runs the tests at the end of the source file: those marked `test` without a server, and those marked `@pg.test` in a server that is made for the run and removed after it. The development server is not touched.

```sh
aorta test states     # only tests with "states" in their name
aorta test all        # on Postgres 15 to 19, after `aorta init all`
aorta test --release  # with the build that `aorta install` makes
```
