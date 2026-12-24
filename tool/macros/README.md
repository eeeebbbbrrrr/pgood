# macros

Works out the types of Postgres's macros with arguments, such as `RelationGetRelid(relation)`, so that `bindgen` can make functions of them. The result is `rules/macros.txt`. It runs when PGOOD is developed, never on a user's machine.

```sh
cd tool && blood build macros.main --release -o macros.out
./macros.out ~/pg/15.19 ~/pg/16.15 ~/pg/17.11 ~/pg/18.6 ~/pg/19rc1 -o ../rules/macros.txt
```

Each `TREE` is a source tree in which `./configure --enable-cassert` and `make` have run, with the server installed in a directory of it (`TREE/*/bin/pg_config`). Give all majors at once, because a macro gets the same types in all of them where the headers allow it.

| Option | Does |
|---|---|
| `-o FILE` | Writes the signatures |
| `--instead FILE` | The macros that have something else in Blood. `../rules/instead.txt` if you leave it out |
| `--left` | Lists the macros that extensions use and that have neither a signature nor something in their place |
| `--clang PATH`, `-j N` | The clang to use, and how many compilations at once |

A line has the majors, a tab and the signature:

```text
15 16 17 18 19	Oid RelationGetRelid(Relation relation)
15 16 17 18 19	void SET_LOCKTAG_RELATION(LOCKTAG &locktag, Oid dboid, Oid reloid)
```

`quiet` behind a signature, after a tab, says that the macro cannot raise an error, so bindings call it without a guard, and Blood without a `?`. Clang decides: compiled as a function, the macro calls nothing and divides by no variable. That has to hold in every major that has the macro, and none may have a function of that name, or an extension that compiles with one major would not with another.

`&` marks an argument that the macro changes, or a struct that it reads in place. The function in Blood takes a pointer there.

## Where the types come from

No type is written by hand.

1. If a newer major has an inline function with that name, its types count for the older majors too.
2. Otherwise clang says what it finds at each use in Postgres's own source, contrib and test modules. The program compiles all of it once more with changed headers, in which each macro also hands its arguments to a `printf` with a wrong format. Clang's warning names the type as the source has it: `'Relation' (aka 'struct RelationData *')`. Where uses differ, the most common type that compiles in every major is taken.
3. Clang then compiles the macro with these types, and says what type the result has and which arguments the macro changes.

A macro that declares something, changes the flow of control or takes the name of a type cannot be a function. Those are in [`rules/instead.txt`](../../rules/instead.txt), with what to write in Blood.
