# Releases and upgrades

People who have version 1.0 of your extension run `ALTER EXTENSION geo UPDATE` to get 1.1. For that, Postgres needs a script of yours. You write it, and pgood says what it has to do and whether it did.

**When you publish a version**, record it:

```sh
pgood release
```

This writes the install script to `sql/released/geo--1.0.sql`. Commit it, and never change it. If the majors have different SQL, there is one file for each, such as `geo--1.0.pg17.sql`.

**For the next version**, raise `version` in `pgood.toml` and run `pgood test`. It creates the old version in a server, compares what is in the catalogs with the new version, and tells the differences:

```text
  FAIL  no upgrade from 1.0 to 1.1: write sql/geo--1.0--1.1.sql. It has to
        create    function area(box)
        drop      function side(box)
        change    function distance(point, point): definition
                    1.0:  IMMUTABLE STRICT
                    1.1:  IMMUTABLE PARALLEL SAFE STRICT
```

`pgood expand area` prints the SQL that creates `area`: copy it into the script. When the script is there, `pgood test` runs it, and fails if anything is still different from a new 1.1, or if Postgres refuses it. It does so on every major that you test, and from every released version, through as many scripts as it takes. `pgood install` and `pgood package` take the scripts along, and `pgood package` refuses if one is missing.

A script for one major only is called `geo--1.0--1.1.pg17.sql`.

## What to know

- **A new library meets old SQL.** Between installing the files and `ALTER EXTENSION UPDATE`, which every database needs, the old SQL calls the new library. So a function that is gone stays in the library, and says that the extension needs an update. That also goes for functions of a version that was written in C or Rust: put its script into `sql/released/`. And a C function must go on taking what it took: if you change the parameters of a function, give it another name in Blood and keep the one in SQL, with `@pg.fn(name: "distance")`. `pgood test` says when that is needed.
- **Your data is yours to check.** Compared are the objects: functions, types, operators, casts, aggregates, tables, views, indexes, triggers, comments and privileges. What the script does with rows is not, and neither is how a value of a type of yours is stored: if you change a struct with `@pg.type`, values that are stored already are read with the new one.
- **The order of columns and enum labels counts.** `ALTER TYPE mood ADD VALUE 'fine' BEFORE 'happy'` puts a label in its place.
