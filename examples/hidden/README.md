# hidden

Hides rows that are marked as deleted. If a table has a column `deleted_at`, no query sees the rows in which it is set. The queries stay as they are.

```text
create table post (id int primary key, title text, deleted_at timestamptz);
insert into post values (1, 'Hello'), (2, 'Oops'), (3, 'News');
update post set deleted_at = now() where title = 'Oops';

select id, title from post;
 id | title 
----+-------
  1 | Hello
  3 | News

explain (costs off) select id from post where title = 'News';
                         QUERY PLAN                          
-------------------------------------------------------------
 Seq Scan on post
   Filter: ((deleted_at IS NULL) AND (title = 'News'::text))

set hidden.show = on;
select id, title, deleted_at is not null as deleted from post;
 id | title | deleted 
----+-------+---------
  1 | Hello | f
  3 | News  | f
  2 | Oops  | t
```

It holds in views, subqueries, functions and outer joins, and for `UPDATE` and `DELETE`. An index `where deleted_at is null` is used. It is a convenience and no protection: anyone can turn it off. `COPY post TO` and `pg_dump` read tables without a plan, and give out every row.

Every session has to load the library: put `hidden` into `session_preload_libraries`, as `pgood.toml` does for the server of `pgood run`.

## What it shows

About PGOOD:

- **Rewriting a query.** A layer for `planner_hook` changes the tree before Postgres plans it. The condition is put where row level security puts its own.
- **Walking a tree.** Postgres knows the parts of each kind of node, and calls `Part` for each. `callbacks.query_tree_walker_impl` passes a value of yours along, here a `Mark`, and another type does not compile.
- **A setting with a callback.** [`@pg.settings`](../../docs/recipes.md#a-setting) is the short way for a setting, and has none. Here it is needed: a kept plan is run without asking the planner again, so nobody would notice the change. When `hidden.show` changes, `Changed` has Postgres make its kept plans again. It must not raise an error, and one that could would not compile.
- **Foreign keys.** Postgres checks them with queries of its own. Those must see every row, or `ON DELETE CASCADE` would leave rows behind.
- **Where it is still low level.** The nodes are read and made through `pgsys`. The compiler checks the types of their fields, not the meaning.

About [Blood](https://blood-lang.org):

- **A struct with names.** `pgsys.NullTest { xpr: .., nulltesttype: pgsys.IS_NULL, .. }` leaves out no field, or it does not compile.

## Before you start

You need `pgood` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
pgood init 18
```

## Run it

```sh
cd examples/hidden
pgood run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
pgood run -c "select id, title from post"  # one statement, without psql
pgood run 17                               # on another major, after `pgood init 17`
pgood stop                                 # stop the server
```

## Test it

```sh
pgood test
```

This runs the tests at the end of the source file, in a server that is made for the run and removed after it. The development server is not touched.

```sh
pgood test foreign    # only tests with "foreign" in their name
pgood test all        # on Postgres 15 to 19, after `pgood init all`
pgood test --release  # with the build that `pgood install` makes
```
