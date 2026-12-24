# patch

Changes to `jsonb` as `jsonb`, by the standard [JSON Merge Patch](https://www.rfc-editor.org/rfc/rfc7396): a patch has the keys that change, and null for those that go. `patched` applies one, `patch_between` makes one of two documents, and `changes` lists what is different.

```text
select patched('{"name": "Ann", "tel": {"home": 1, "work": 2}}', '{"tel": {"work": null, "cell": 3}}');
                    patched                     
------------------------------------------------
 {"tel": {"cell": 3, "home": 1}, "name": "Ann"}

select patch_between('{"a": 1, "b": {"c": 2, "d": 3}}', '{"a": 1, "b": {"c": 4}}');
       patch_between        
----------------------------
 {"b": {"c": 4, "d": null}}

select * from changes('{"a": 1, "b": {"c": 2, "d": 3}}', '{"a": 1, "b": {"c": 4}}');
 path  | was | now 
-------+-----+-----
 {b,c} | 2   | 4
 {b,d} | 3   | 
```

Lists are replaced as a whole. A patch cannot set a key to null, because null takes it away. `patch_between` says so if it would have to.

## What it shows

About Aorta:

- **`jsonb` without parsing.** `doc.read()?` gives an `aorta.Json`, an enum to match on. It lies over Postgres's bytes, and a key is found by halving.
- **Making a `jsonb`.** Put values into an `aorta.NewObject`, among them parts of other documents as they are, and `cx.jsonb_of(o)?` makes one of it. `x.jsonb(cx)?` makes one of any part of a document, as `changes` does.
- **Comparing.** `a.equals(b)?` is SQL's `=`: 1.0 and 1 are the same number.
- **Recursion.** `pgapi.Backend.check_stack_depth()?` at each level turns a document that is too deep into an error. Without it the session would crash.
- **An error with a detail.** `aorta.Error { state: .., message: .., detail: .. }` has all the fields that Postgres has for one.

About [Blood](https://blood-lang.org):

- **`let .Object(p) = patch else { return .. }`** takes what is in one case of an enum, and leaves the function in all others.
- **`if d.entry(i)? is .Some((key, was))`** does the same for one block.

## Before you start

You need `aorta` on your `PATH` ([how to build it](../../tool/cli/README.md)) and a Postgres that it knows. This downloads and builds one, once:

```sh
aorta init 18
```

## Run it

```sh
cd examples/patch
aorta run
```

This builds the extension, creates it in a development server that belongs to this checkout, and opens `psql`. Try the statements above. The first build takes about a minute, later ones seconds.

```sh
aorta run -c "select patched('{\"a\": 1}', '{\"b\": 2}')"  # one statement, without psql
aorta run 17                                               # on another major, after `aorta init 17`
aorta stop                                                 # stop the server
```

## Test it

```sh
aorta test
```

This runs the tests at the end of the source file in a server that is made for the run and removed after it. The development server is not touched.

```sh
aorta test standard   # only tests with "standard" in their name
aorta test all        # on Postgres 15 to 19, after `aorta init all`
aorta test --release  # with the build that `aorta install` makes
```
