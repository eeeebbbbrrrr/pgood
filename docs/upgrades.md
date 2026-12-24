# Releases and upgrades

People who have version 1.0 of your extension run `ALTER EXTENSION geo UPDATE` to get 1.1. For that, Postgres needs a script. aorta writes it, runs it, and asks you what only you can know.

**When you publish a version**, record it:

```sh
aorta release
```

This writes the install script to `sql/released/geo--1.0.sql`. Commit it, and never change it. If the majors have different SQL, there is one file for each that differs, such as `geo--1.0.pg17.sql`.

**For the next version**, raise `version` in `aorta.toml`, and when your changes are done:

```sh
aorta upgrade
```
```text
pg18  comparing 1.0 with 1.1
sql/geo--1.0--1.1.sql
  written. An upgrade from 1.0 with it equals a new 1.1 on pg18
Read it, and commit it. `aorta test` runs it from now on.
```

aorta creates both versions in a server, compares what the catalogs have, and writes what turns the one into the other, for every major in `aorta.toml`. Then it runs the script and compares again, so "equals" is a result and not a hope. The script is yours from then on: aorta writes over it only with `--force`. After another change to the SQL, `aorta test` tells what is missing, and you add it by hand or write the script anew.

`aorta test` runs the scripts from every released version, on every major that you test, and fails if something differs from a new 1.1. `aorta install` and `aorta package` take them along.

Whether each version has a library file of its own is for those who run the servers: [one library, or one for each version](../tool/cli/README.md#one-library-or-one-for-each-version). The scripts in your project are the same for both.

## What is asked

Nothing that could lose data, or an object that somebody built on, is written as a statement. It becomes a comment:

```sql
-- DECIDE: table places has other columns, and users can have rows of it. If they lose nothing that they need, and each of these can be done, write:
--   ALTER TABLE places DROP COLUMN note;    -- and what is in it
```

Put what you want in its place, or remove the comment if nothing has to be done. Until then `aorta test` fails, and `aorta release` and `aorta package` refuse.

| You changed | The script |
|---|---|
| a function, view, operator, cast or aggregate | replaces it in place where Postgres can. Else it drops it and creates it anew |
| labels of an enum, attributes of a composite, columns of a table | adds new ones. It asks about those that are gone, renamed, of another type or in another order |
| constraints, indexes, triggers, defaults, comments, privileges | changes them |
| the fields of a `@pg.type` struct | asks: values that users have stored are not converted |
| the name of a type or a table | asks whether it is the same one, since a rename keeps the data |
| something is gone | drops it. For a table or a sequence it asks |
| SQL of your own that makes no object, such as `insert` | asks whether a database that has the old version needs it too |

Drops are without `CASCADE`: if a view or an index of a user needs what goes, Postgres refuses the upgrade, says what needs it, and all stays as it was.

If majors need different scripts, those that differ from the newest get their own, such as `geo--1.0--1.1.pg16.sql`.

To try an upgrade by hand, with data in it, use the development server, which has the released versions too: `aorta run`, then `drop extension geo; create extension geo version '1.0';`.

## What to know

- **A new library meets old SQL.** Between installing the files and `ALTER EXTENSION UPDATE`, which every database needs, the old SQL calls the new library. So a function that is gone stays in the library, and says that the extension needs an update. That also goes for functions of a version that was written in C or Rust: put its script into `sql/released/`. And a C function must go on taking what it took: if you change the parameters or the result of a function, give it another name in Blood and keep the one in SQL, with `@pg.fn(name: "distance")`. `aorta upgrade` and `aorta test` say when that is needed.
- **What a script does with rows is yours to check.** Compared are the objects: functions, types, operators, casts, aggregates, tables, views, indexes, triggers, comments and privileges.
- **How a value is stored** is in a comment of the install script, `-- stored: point (x: f64, y: f64)`. That is how a change is noticed. A version from before aorta has no such line, and then nobody asks.
