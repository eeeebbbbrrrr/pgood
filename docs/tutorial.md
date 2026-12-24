# Your first extension

This takes you from a clean machine to an extension that somebody else can install: `contacts`, with a function, a type, a set, a hook, tests and a package. You should know Postgres. You need not know [Blood](https://blood-lang.org): what you need of it is explained where it comes up.

Every command and every output here is real. [`tool/tutorial/try`](../tool/tutorial/try) runs this page from its text.

## 1. Install Aorta

Follow [Installing Aorta](install.md). Then build a Postgres to develop with. It goes into `~/.aorta` and touches no other Postgres on your machine:

```sh
aorta init 18
```
```text
...
pg18  18.7     built       /home/you/.aorta/pg/18/18.7/bin/pg_config   built
```

If something is missing, `aorta doctor` says what, and how to get it.

## 2. Make a project and run it

```sh
aorta new contacts
cd contacts
aorta run -c "select greet('you')"
```
```text
contacts/
  package.blood
  aorta.toml
  src/contacts.blood
  AGENTS.md
  README.md
  .gitignore
Next: cd contacts && aorta run
pg18  building for the first time, which takes a minute
making bindings for PostgreSQL 18.7
pg18  built in 25 s, contacts created   postgresql://you@localhost:23593/contacts
    greet    
-------------
 Hello, you!
(1 row)
```

`aorta run` compiled the source, wrote the SQL script, started a Postgres server that belongs to this directory, ran `create extension` and then your statement. Without `-c` it opens `psql`. The server keeps running, so the next time is quick. `aorta stop` stops it.

- `src/contacts.blood` is the code. The SQL comes from it: you write no `CREATE FUNCTION` and no control file.
- `aorta.toml` says what the extension is called, its version, and which Postgres majors it is for.
- `AGENTS.md` tells a coding agent how to work here. It is a good summary for people too.

## 3. A function

Replace what is in `src/contacts.blood` with this:

<!-- file: src/contacts.blood -->
```blood
/// People and their addresses.
namespace contacts

/// The first letter of each name: `Ada Lovelace` is `AL`.
@pg.fn(immutable, parallel_safe)
pub fn initials(name: str) -> str {
    let out = ""
    for word in std.text.split_views(name, " ") {
        for c in word.chars() { out.push_char(c); break }
    }
    out
}

test "initials of ordinary and of odd names" {
    assert initials("Ada Lovelace") == "AL"
    assert initials("  Åsa   Ek ") == "ÅE"
    assert initials("") == ""
}
```

```sh
aorta run -c "select initials('Ada Lovelace')"
```
```text
pg18  built in 1.2 s, contacts created again, because its SQL has changed   postgresql://you@localhost:23593/contacts
 initials 
----------
 AL
(1 row)
```

`@pg.fn` makes a function one of SQL. The types in its signature decide the types in SQL: `str` is `text`, `i32` is `integer`, and [so on](functions.md). The `///` comment becomes the comment that `\df+` shows. In Blood, the last expression of a function is its result, and `let` makes a variable.

The extension was created again because its SQL changed. Tables that you made stay, and those that belong to the extension start empty again. If a table or a view of yours uses something of the extension, `aorta run` says so and changes nothing; `--fresh` starts over with an empty database. A change inside a function leaves everything as it is.

A `test` runs without a server, so it takes no time:

```sh
aorta test
```
```text
pg18  contacts  dev  seed 63500
  pure     1 passed (0 cached)
  server   0 passed   0.0 s
```

**Views.** `split_views` does not copy the words. Each `word` is a *view*: a place in `name`. The compiler knows that, and refuses a program in which a view is still used when what it looks into is gone. To keep a view, copy it: `word.to_owned()`. This matters here because Postgres's own memory is lent to you in the same way, and a pointer that lives too long is a classic crash of a C extension.

## 4. A type, and errors

Add this at the end of the file:

<!-- add: src/contacts.blood -->
```blood
/// An email address, `name@domain`. The domain is kept in small letters, because there case does not matter.
@pg.type @pg.ordered @pg.hashed
@derive(Eq, Ord, bind.Pack) pub struct Email { pub name: str, pub domain: str }

impl aorta.InOut for Email {
    fn parse(text: str) -> Email fails { aorta.Error } {
        let parts = text.trim().split("@")
        if parts.len() != 2 || parts[0].is_empty() || !parts[1].contains(".") { fail aorta.bad_input("email", text) }
        Email { name: parts[0].clone(), domain: std.text.lower(parts[1]) }
    }
    fn print(e: Email) -> str { "${e.name}@${e.domain}" }
}

/// The part behind the @.
@pg.fn(immutable, parallel_safe)
pub fn domain(e: Email) -> str { e.domain.clone() }
```

```sh
aorta run -c "select 'ada@Example.ORG'::email, domain('bob@example.com')"
aorta run -c "select 'nobody'::email"
```
```text
pg18  built in 1.3 s, contacts created again, because its SQL has changed   postgresql://you@localhost:23593/contacts
      email      |   domain    
-----------------+-------------
 ada@example.org | example.com
(1 row)

pg18  contacts unchanged   postgresql://you@localhost:23593/contacts
ERROR:  invalid input syntax for type email: "nobody"
LINE 1: select 'nobody'::email
               ^
```

`@pg.type` makes a struct a type of SQL. `parse` reads its text form, and `print` writes it. `@pg.ordered` and `@pg.hashed` add the comparison operators and the operator classes, so indexes, `ORDER BY`, `GROUP BY` and `UNIQUE` work. The line with `@derive` lets Blood write how two addresses compare, and how one is stored.

**`fails`** says which errors a function can raise. `fail` raises one, and what calls the function must either handle it or let it pass, with a `?` behind the call. Nothing is raised that a signature does not name. An error that leaves your function becomes an ordinary error of Postgres, with a code, and the transaction ends as usual. To raise one with your own words:

```blood
fail aorta.Error.new(pgsys.ERRCODE_INVALID_PARAMETER_VALUE, "what is wrong")
```

To tell users what to do about it, write the fields instead: `fail aorta.Error { state: .., message: .., hint: "Write it as name@host." }`. There is a `detail` as well, and [more](recipes.md#an-error-that-helps).

## 5. A set

A function that returns rows has a last parameter that takes them. Call it once for each row:

<!-- add: src/contacts.blood -->
```blood
/// Every address in a text.
@pg.fn(immutable, parallel_safe, rows: 10)
pub fn emails_in(text: str, row: Email -> () fails E) fails { E } {
    for word in std.text.split_views(text, " ") {
        let e = Email.parse(word.to_owned()) catch { _ => continue }
        row(e)?
    }
}
```

```sh
aorta run -c "select e, domain(e) from emails_in('write to ada@example.org or bob@example.com') e"
```
```text
pg18  built in 1.3 s, contacts created again, because its SQL has changed   postgresql://you@localhost:23593/contacts
        e        |   domain    
-----------------+-------------
 ada@example.org | example.org
 bob@example.com | example.com
(2 rows)
```

`catch` handles an error on the spot: a word that is no address is skipped. `fails { E }` means "whatever `row` raises", and the `?` lets it pass. For several columns, and for sets that make a row only when it is wanted, see the examples [`words`](../examples/words) and [`numbers`](../examples/numbers).

## 6. A hook

Now something that only an extension can do. This refuses a `DELETE` without a `WHERE`, whoever sends it. It looks at Postgres's own structures, so first allow that in `package.blood`, with `ffi: Ffi {}`. Until now the compiler refused all code of yours that follows a raw pointer; from here on, only functions that ask for it may, with `needs { pgsys.Raw }`:

<!-- file: package.blood -->
```blood
Package {
    name: "contacts"
    src: "src"
    ffi: Ffi {}
    deps: [Dep { name: "pgsys", allow_ffi: true }]
}
```

Then add this to `src/contacts.blood`:

<!-- add: src/contacts.blood -->
```blood
/// Refuses a `delete` that has no `where`.
pub layer Careful: pgapi.planner_hook needs { pgapi.Chain, pgapi.Fields, pgsys.Raw } {
    fn call(move h: pgapi.planner, cx: pgapi.MemoryContext) -> view pgapi.PlannedStmt fails { aorta.Error } {
        let query = h.parse.get()
        if query.commandType == pgsys.CMD_DELETE && query.jointree.read().quals.is_null() {
            fail aorta.Error.new(pgsys.ERRCODE_CARDINALITY_VIOLATION, "this deletes every row: add a WHERE clause")
        }
        h.prev(cx)?
    }
}
```

There is nothing to register: a `layer` for `pgapi.planner_hook` is found and installed. `h` has the parameters of Postgres's `planner`, and `h.prev(cx)` calls the previous hook, or Postgres itself if there is none.

**`needs`** says what a function uses beyond its parameters. `pgapi.Chain` is the right to call the previous hook, `pgapi.Fields` to read Postgres's structs, and `pgsys.Raw` to follow a bare pointer. So a signature shows what code can do, and `initials` above, which needs nothing, cannot touch the server at all. If you leave one out, the compiler names it. Take out `pgapi.Fields`:

<!-- do: sed 's/Chain, pgapi.Fields/Chain/' src/contacts.blood > new && mv src/contacts.blood kept && mv new src/contacts.blood -->
```sh
aorta check
```
```text
src/contacts.blood:49:21: this call needs `pgapi.Fields`, which the enclosing definition does not hold — write `needs { pgapi.Fields }` on it, or provide it at the root [service_wiring]
  49 |         let query = h.parse.get()
     |                     ^
...
1 mistake
```

**`move`** means that the function takes `h` for itself, and that using it up is the end of it. `h.prev` does that. So a hook that runs the planner twice does not compile. Put `h.prev(cx)?` there two times:

<!-- do: sed 's/^        h.prev(cx)?$/        let plan = h.prev(cx)?;&/' kept | tr ';' '\n' > src/contacts.blood -->
```sh
aorta check
```
```text
src/contacts.blood:55:9: use of moved value `h` [use_after_move]
  55 |         h.prev(cx)?
     |         ^
  src/contacts.blood:54:20: `h` moved here
  hint: use `h` before that. Text, a list and the like can also be moved as a copy, `h.clone()`. What stands for something of Postgres has no copy, and is gone once it is closed or freed

1 mistake
```

Many rules of Postgres's C API are written this way: what must be closed, what may be freed only once, what dies with its memory context. Aorta reads them from Postgres's source. Undo both changes before you go on.

<!-- do: mv kept src/contacts.blood -->
```sh
aorta run -c "create table people (name text, email email unique)"
```
```text
pg18  built in 1.4 s, contacts updated, with its tables and data as they were   postgresql://you@localhost:23593/contacts
pg18  Hooks work only in sessions that have loaded contacts, by calling one of its functions. To load it in every session,
      write in aorta.toml under [run]: conf = { session_preload_libraries = "contacts" }
CREATE TABLE
```

Do what it says. Add to `aorta.toml`:

<!-- add: aorta.toml -->
```toml
[run]
conf = { session_preload_libraries = "contacts" }
```

```sh
aorta run -c "delete from people"
```
```text
pg18  contacts unchanged   postgresql://you@localhost:23593/contacts
ERROR:  this deletes every row: add a WHERE clause
```

More about them is in [Hooks and callbacks](callbacks.md).

## 7. Tests in a server

`@pg.test` marks a test that runs inside Postgres, in a transaction that is rolled back afterwards. It gets SQL through a service, which it `needs`:

<!-- add: src/contacts.blood -->
```blood
@pg.test pub fn deleting_everyone_is_refused() needs { aorta.testing.Server } fails { aorta.Error } {
    aorta.testing.Server.run("create temp table t as select e from emails_in('ada@example.org bob@example.com') e")?
    assert aorta.testing.Server.error("delete from t")?.message == "this deletes every row: add a WHERE clause"
    aorta.testing.Server.run("delete from t where domain(e) = 'example.com'")?
    assert aorta.testing.Server.value("select string_agg(e::text, ' ') from t")? == "ada@example.org"
}

@pg.test pub fn addresses_differ_only_before_the_at() needs { aorta.testing.Server } fails { aorta.Error } {
    assert aorta.testing.Server.value("select 'a@X.org'::email = 'a@x.ORG' and 'A@x.org'::email <> 'a@x.org'")? == "t"
}
```

```sh
aorta test
```
```text
pg18  contacts  dev  seed 73583
  pure     1 passed (0 cached)
  server   2 passed   0.6 s
```

The tests have a server of their own, made for the run. An `assert` that fails shows both sides and its line. `aorta test NAME` runs only the tests with `NAME` in their name.

`aorta.toml` lists the majors that the extension is for. `aorta init all` builds the others, and then `aorta test all` runs the tests on each of them. What only some majors can do gets `@pg.only(min: 17)` in front, also a whole function. To see how the SQL of two majors differs:

```bash
diff <(aorta expand 15) <(aorta expand 18)
```

## 8. Give it to others

A package is built for the Postgres that people run, not for the one that aorta built to develop with. So get that one, with its headers. On Debian and Ubuntu, from the packages of postgresql.org:

```sh
sudo apt install postgresql-common ca-certificates
sudo /usr/share/postgresql-common/pgdg/apt.postgresql.org.sh -y
sudo apt install postgresql-18 postgresql-server-dev-18
```

On other systems, [postgresql.org](https://www.postgresql.org/download) says how; on a Mac, `brew install postgresql@18` will do. Then:

```sh
aorta package
```
```text
...
/home/you/contacts/dist/contacts-0.1.0-pg18-linux-x86_64.tar.gz
  Built for Postgres 18.7 in /usr/lib/postgresql/18/bin
  For Postgres 18 on linux x86_64, glibc 2.34 or later. There: tar xzf contacts-0.1.0-pg18-linux-x86_64.tar.gz && sudo contacts-0.1.0-pg18-linux-x86_64/install.sh
  When you publish it, run `aorta release`: then later versions are tested as upgrades from 0.1.0.
  The project has no LICENSE file, so nobody knows whether they may use this.
```

The archive has the library, the SQL and an installer. It fits servers with the same major and system, and with a glibc that is not older. If you call functions that Postgres only got in a minor release, `package` says so, such as "loads on 18.7 and newer: heap_datum_check", and the installer refuses an older server. Take it to one, which needs nothing of Aorta or Blood:

<!-- part: server -->
```sh
tar xzf contacts-0.1.0-pg18-linux-x86_64.tar.gz
sudo contacts-0.1.0-pg18-linux-x86_64/install.sh
sudo -u postgres psql -c "create extension contacts" -c "select domain('ada@example.org')"
```
```text
...
CREATE EXTENSION
   domain    
-------------
 example.org
(1 row)
```
<!-- part: author -->

For the hook to work in every session there, put `session_preload_libraries = 'contacts'` into its `postgresql.conf`.

## 9. The next version

You have given 0.1.0 to others, so record what it was:

```sh
aorta release
```
```text
sql/released/contacts--0.1.0.sql
Commit this. For the next release, raise `version` in aorta.toml; `aorta upgrade` then writes the upgrade script.
```

Then add a function, and raise the version in `aorta.toml` to 0.2.0:

<!-- add: src/contacts.blood -->
```blood
/// Whether two people have the same provider.
@pg.fn(immutable, parallel_safe)
pub fn neighbors(a: Email, b: Email) -> bool { a.domain == b.domain }
```
<!-- do: sed 's/^version = .*/version = "0.2.0"/' aorta.toml > new && mv new aorta.toml -->
```sh
aorta test
```
```text
pg18  contacts  dev  seed 73583
  pure     1 passed (0 cached)
  server   2 passed   0.6 s
  FAIL  no upgrade from 0.1.0 to 0.2.0: write sql/contacts--0.1.0--0.2.0.sql. It has to
        create    function neighbors(email,email)
        `aorta upgrade` writes it for you.
```

So let it:

```sh
aorta upgrade
```
```text
pg18  comparing 0.1.0 with 0.2.0
sql/contacts--0.1.0--0.2.0.sql
  written. An upgrade from 0.1.0 with it equals a new 0.2.0 on pg18
Read it, and commit it. `aorta test` runs it from now on.
```

The script creates `neighbors`. It is yours to read and change, and `aorta test` runs it like the rest of your code:

```sh
aorta test
```
```text
pg18  contacts  dev  seed 73583
  pure     1 passed (0 cached)
  server   2 passed   0.6 s
  upgrade  1 passed, from 0.1.0   0.5 s
```

aorta created 0.1.0, ran `ALTER EXTENSION contacts UPDATE`, and found the same in the catalogs as after creating 0.2.0. More is in [Releases and upgrades](upgrades.md).

You can stop your development server now:

```sh
aorta stop
```
```text
pg18  stopped
```

## Where to go from here

- [Functions and their types](functions.md): every type that you can write, NULL, arrays, `jsonb`.
- [Hooks and callbacks](callbacks.md): the planner, the executor, index access methods.
- [Releases and upgrades](upgrades.md): what is written for you, what you decide, and what can go wrong between two versions.
- [The examples](../examples/README.md): aggregates, triggers, operators, enums, and one large extension.
- [All commands](../tool/cli/README.md), or `aorta --help`.

**If you know pgrx:**

| pgrx | Aorta |
|---|---|
| `cargo pgrx init`, `new`, `run`, `test`, `package` | `aorta init`, `new`, `run`, `test`, `package` |
| `#[pg_extern]` | `@pg.fn` |
| `#[derive(PostgresType)]` | `@pg.type`; the text form is always yours |
| `TableIterator`, `SetOfIterator` | a last parameter `row`, or `@pg.series` |
| `#[pg_aggregate]`, `#[pg_operator]`, `#[pg_trigger]` | `@pg.aggregate`, `@pg.operator`, `@pg.trigger` |
| `fn_call` | `cx.function("f(int4)")?.call((x,))?` |
| `AnyElement`, `VariadicArray<T>` | `aorta.Any`, whose `elements()` are the values of an array; `[T]` with `@pg.arg(variadic)`, or `[aorta.Any]` |
| `AnyNumeric`, `Range<T>`, `JsonB` | `aorta.Numeric`, `aorta.Range<T>`, `aorta.Jsonb`, all read in place |
| `#[pg_test]` | `@pg.test` |
| `cargo pgrx schema` | `aorta expand` |
| `error!`, `ereport!`, panics | `fail` and `?`, and `fails` in the signature |
| `pg_sys` and `unsafe` | `pgapi`, whose types state the rules; `pgsys` with `needs { pgsys.Raw }` for the rest |
| features `pg15` to `pg19` | `versions` in `aorta.toml`; `@pg.only(min: 17)` on what differs |
