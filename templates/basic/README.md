# my_extension

A PostgreSQL extension in [Blood](https://blood-lang.org), built with [Aorta](https://github.com/eeeebbbbrrrr/aorta).

    aorta run          # build it, create it in a server of its own, open psql
    aorta test all     # run the tests on every Postgres major in aorta.toml
    aorta install      # copy a release build into your Postgres

Then, in psql:

    select greet('world');
