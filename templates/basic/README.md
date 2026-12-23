# my_extension

A PostgreSQL extension in [Blood](https://blood-lang.org), built with [PGOOD](https://github.com/eeeebbbbrrrr/pgood).

    pgood run          # build it, create it in a server of its own, open psql
    pgood test all     # run the tests on every Postgres major in pgood.toml
    pgood install      # copy a release build into your Postgres

Then, in psql:

    select greet('world');
