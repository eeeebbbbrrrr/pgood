# 03. Types and calls

How values cross between Postgres and Blood, what each crossing copies, and how functions, set-returning functions and aggregates receive and return them. Owns R6; serves R3, R4, R5, R8 and R10. Builds on [00-architecture.md](00-architecture.md).

**What is written by hand is conversion**: reading a value, and building one. What Postgres can do with a value, such as adding two `numeric`s or comparing two texts, is a function of Postgres's own and comes from the generator (`pgapi`, 07).

**Evidence.** Blood 0.0.19, source at commit `ffbc467`; pgrx 0.20.1; Postgres 15.19, 16.15, 17.11, 18.6 and 19rc1. Paths are relative to those repositories. **RAN**: compiled and executed on macOS arm64 and Linux x86-64. **CHECKED**: accepted or rejected by `blood check`, not executed. **VERIFIED**: read at the cited symbol. **ASSUMED**: has a probe in section 14. The programs are deleted; [the last commit that had them](https://github.com/eeeebbbbrrrr/aorta/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/types) keeps them, with a stand-in for `aorta` in `common/` (views, handles, builders, flat types, copy counts) that TYPES-W2 to W6 and W13 can start from. Statements about Postgres internals without a mark come from its headers and documented behavior.

No Aorta library exists. "RAN" refers to probes with the shapes described here, over generated bindings and entry points.

## 1. Decisions

| # | Decision | Section |
|---|---|---|
| T1 | Conversion traits are pure. They describe or decode; library functions and glue do every read, detoast and allocation. | 3 |
| T2 | Borrowed Postgres values are small `Copy` structs with an anchor field. | 4 |
| T3 | Text, bytes and array parameters may be plain `str`, `[u8]` and `[T]`. They are zero-copy views, and the author's function needs no effects to read them. | 5 |
| T4 | A handle type (`Text`, `Array<T>`, ...) is for values you may not read, may read in part, or want to return unchanged. | 5 |
| T5 | A handle holds the datum as given. Nothing is detoasted until contents are asked for. | 5 |
| T6 | Results are built in place in the result context, by builders and positional writes, when the author wants zero extra copies; returning an owned Blood value costs one. | 6 |
| T7 | `view str` is minted only from UTF-8. Otherwise the value is converted, with a copy, or read as bytes. | 5.3 |
| T8 | Postgres dates and times get their own types. Blood's `std.time.Timestamp` cannot represent them all. | 7.2 |
| T9 | Custom types have three storage classes: fixed, flat and packed. The first two are zero-copy. | 9 |
| T10 | Set-returning functions materialize by default; value-per-call is available. | 10 |
| T11 | Aggregate state is a flat block by default. State that owns Blood memory is parked in the aggregate's context as 02's `Held<T>`. | 11 |
| T12 | Every borrowed value that a raw datum turns into names its lender in the call. There is no unanchored form in the safe API. | 4 |

## 2. What the probes established

Every server probe runs on the five majors, in dev and release builds. Copies are counted: the C side counts what it detoasts, allocates and copies, and Blood reports the address of each view, so a copy made on Blood's side shows up as an address outside the argument.

| Finding | Consequence |
|---|---|
| A trait method cannot declare `needs` (RAN: `old_syntax`, "traits are strictly pure"; `compiler/resolve/items.blood`). | T1. 04 and 05 found the same. |
| A non-`Copy` anchored value cannot be put in `Option<T>`, a tuple or `Vec<T>` by generic code (`moved_read_param`). A `Copy` one can. | T2 |
| With `Copy` handles, use after the lender is gone is still rejected through a tuple, `Option`, `Array<T>`, `Map` and an escape from a child context (CHECKED, five negative programs). | T2 is not a weakening. This answers part of 00's A15. |
| `str`, `[f64]` and `view Point` parameters read Postgres memory with no copy, inline and toasted (RAN). | T3 |
| Text with 1-byte and 4-byte headers, compressed, and external up to 3,000,000 bytes: the view points into the argument unless it is toasted, and then there is one detoast. A handle that is only returned comes back still toasted. | T5 |
| `a.fill() { out => out[i] = ... }` writes straight into a palloc'd `float8[]`. A failure and a bounds trap inside it both became SQL errors; 200,000 failures in a loop were caught (RAN). | T6 |
| 300,000 groups each held a live Blood state with a `Map`; the drop callback ran once for each (RAN, five majors). | T11 |
| A writable slice cannot be made from a raw pointer (`cannot_mutate_immutable_borrow`; also `compiler/own/mut_slice_tests.blood`). | Section 6.3 works around it. |
| Blood drops a local after its **last use**, not at the end of its scope. Taking an address and then calling C used freed memory and crashed the first version of the parking code. | Rule in 13.1 |
| `s.split(" ")` and `std.text.split_views(s, " ")` are refused with `view_escapes` when `s` is a `view str`, and accepted when `s` is a `str` parameter (CHECKED). It happens with no Aorta type involved. | Section 5.2 |
| `-> view str from { t }` on a function that borrows `t` ties the result to the caller's local `t`, not to what `t` borrows from. A view read through a local handle could then not be returned. With `move t` it can, and wrong uses are still refused (CHECKED, both). | Section 4.1 |
| `mut` on a parameter ends earlier views only if the body writes the parameter or passes it `mut` to a service operation. Blood reads the body, not the signature (CHECKED, both). | Section 4.5 |
| `std.bytes.of_str(s)` copies the text. Passing `s` where `[u8]` is expected does not (RAN). | Section 5.2 |
| A trait can take a type parameter, `Flat<T>`, but cannot have an associated type (`syntax_error`). | Section 9.2 |
| Services cannot have generic operations (`not_built_yet`). | Section 4.4 |

## 3. Conversion model

### 3.1 The body

The entry point belongs to 02 (section 2.1) and the glue body to 04 (section 5). Arguments and results go by value, a type held by reference as its `Datum`. Everything below happens inside the glue body, in generated Blood.

### 3.2 `Pass`: how a type crosses

04 resolves each parameter and result to a `SqlShape` before it writes glue. Its `pass` field takes these values. Each has one argument helper and one result helper in `aorta`.

| `Pass` | Blood spelling | Argument helper | Result helper |
|---|---|---|---|
| `Bits` | `i16`, `i32`, `i64`, `f32`, `f64`, `bool`, `Date`, `Oid`, ... | `arg_bits<T: Bits>(a, i)` | `ret_bits` |
| `Pod` | `view P`, or `P` for a `Copy` struct | `arg_pod<T>(a, i) -> view T` | `ret_pod`: palloc and one copy |
| `Fixed` | `Uuid`, `TimeTz`, `MacAddr`, `Tid` | `arg_fixed<T: FixedBytes>(a, i)`: decoded from bytes | `ret_fixed` |
| `Str` | `str`, `view str` | `arg_str(cx, a, i)? -> view str` | `ret_str`: palloc and one copy |
| `Bytes` | `[u8]`, `Vec<u8>` | `arg_bytes(cx, a, i)? -> [u8]` | `ret_bytes` |
| `Slice` | `[T]`, `Vec<T>` | `arg_slice<T>(cx, a, i)? -> [T]` | `ret_slice` |
| `Handle` | `Text`, `Bytea`, `Array<T>`, `Numeric`, `Jsonb`, `Tuple`, `Range<T>`, `Any`, ... | `arg<T: FromDatum + Copy>(cx, a, i)` | `ret_word`: the datum itself |
| `Decode` | `Decimal`, `std.json.Value`, `@pg.type(packed)` | `arg_decode<T: FromCell>` | `ret_decode` |
| `Label` | `@pg.enum` | `arg_label<T: Labels>` | `ret_label` |
| `Row` | `@pg.composite` | `arg_row<T: FromRow>` | `ret_row<T: IntoRow>` |

The names show the kinds. What is built has no `Pass` in the runtime: which form a type takes is a table of the tool, `tool/schema/src/value.blood`, and 3.5 has it. `Pod` and `Fixed` differ because of alignment and size, explained in 7.3.

### 3.3 Traits

```blood
@derive(Copy) pub enum Cell { Null, Word { w: u64 }, Bytes { b: [u8] } }
@derive(Copy, Eq) pub enum Want { Word, Bytes }

/// A datum word that is already the value, or a handle around it. Pure.
pub trait FromDatum { fn from_word(cx: Context, d: u64) -> Self from { cx }; }

/// A value decoded from contents. Owns its result.
pub trait FromCell {
    fn want() -> Want;
    fn from_word(w: u64) -> Self fails { Error };
    fn from_bytes(b: [u8]) -> Self fails { Error };
}

/// The other direction. The callback style lets a cell borrow from the value.
pub trait IntoDatum { fn emit(x: Self, k: Cell -> ()); }
pub trait IntoRow { fn emit_row(x: Self, k: Cell -> ()); }
```

- **Why a callback in `emit`.** A `Cell` that borrows from inside an `Option` or enum payload cannot be returned from a `match` (`view_escapes`, RAN). Passing it to a closure is accepted. `IntoDatum` for `Option<T>` is then two arms.
- **Why two reading traits.** `FromDatum` keeps the anchor and copies nothing. `FromCell` is for owned results, and works in generic code. It answers 05's N4: `Row.get<T: FromCell>` asks a service operation for a cell of the wanted kind, which detoasts if necessary, and then calls the pure decoder. A stub of exactly this, for `i64`, `str` and NULL, ran under `blood test`.
- `IntoRow` is implemented for tuples up to 16 and generated for `@pg.composite` structs. Tuples of 2 ran.
- An author type gets these impls from the generator, in the projected copy of the author's package (04, section 4.2).

### 3.4 NULL

| Author writes | SQL NULL arrives as |
|---|---|
| no `Option` anywhere | nothing: the function is `STRICT` |
| `Option<T>` | `.None` |
| `T` beside an `Option<U>` | error `22004` before Blood runs |
| `-> Option<T>` | `.None` returns NULL |
| `Rows<(A, Option<B>)>` | `.None` is a NULL column |
| `[T]` for an array with a NULL element | error `22004`, "array must not contain nulls" |
| `Array<T>` | `a.get(i)? -> Option<T>` |

There is no way to read a NULL as a zero datum in the safe API.

### 3.5 What is built

`bool`, `"char"`, `int2/4/8`, `float4/8`, `oid`, `uuid`, `date`, `time`, `timestamp`, `timestamptz`, `interval`, `text`, `varchar`, `char(n)`, `bytea`, `name`, `void`, NULL for each, and arrays, on five majors. The runtime half is [`runtime/aorta`](../../runtime/aorta/): `mint.blood`, `text.blood`, `array.blood`, `fixed.blood`, `build.blood`. The half that writes glue is one table, [`tool/schema/src/value.blood`](../../tool/schema/src/value.blood). It goes by the text of a type; CODEGEN-W4 puts the `SqlType` trait in its place.

| Author writes | C passes | Blood makes |
|---|---|---|
| `i32` and other `Bits` | the value | nothing |
| `str`, `view str`, `[u8]` | address and length: `PG_GETARG_VARLENA_PP`, `VARDATA_ANY`, `VARSIZE_ANY_EXHDR` | a view, after the check of 5.3 |
| `[T]` of a fixed `T` | address, number, and `array_contains_nulls` | a view, or error `22004` |
| `aorta.Text`, `Varchar`, `BpChar`, `Bytea`, `Name`, `Array<T>`, ... | the datum | a handle; nothing is read |
| `Option<T>` | also `PG_ARGISNULL`, or an address of 0 | `.None` |
| `std.Uuid`, `aorta.Date`, `Time`, `Timestamp`, `TimestampTz`, `Interval` | the datum; NULL as a flag, because 0 is midnight of 2000-01-01 | the value |
| `aorta.Jsonb` | the datum | a handle (7.5) |
| a type with `@pg.enum`, `@pg.composite`, `@pg.domain` or `@pg.type` | the datum | the author's enum or struct (7.6, 7.8, 9) |
| `pgsys.Datum` with `@pg.arg(type: ..)` | the datum | the word itself |
| `std.ffi.MutPtr<T>` | the address: `internal` | the pointer (7.9) |
| `[str]`, `[Option<T>]`, `Vec<Option<T>>`, lists of the author's types | the datum | a list made for the call, whose texts are lent |

A result can also be `Vec<[T; 2]>`, an array of two dimensions: the length of a row is in the type, so rows cannot differ. As an argument that is a mistake, because SQL decides the shape there: `aorta.Array` tells it.

- **C applies Postgres's own argument macros before any Blood frame of this call exists.** So a compressed argument is fetched without a guard, exactly as in a function written in C. Where that error goes is Postgres's business and not ours.
- **No text of an argument is copied**: not a `str`, not one in an `Option`, a list or a composite. Where a type of the author's has a `str`, the glue puts a *lent* one (`aorta.lent`): an address and a length with Blood's own mark for bytes that belong to another. Blood never frees those, and `clone` copies them. That is what it makes itself when a `view str` is passed as a `str`. A parameter of a function is borrowed, so the author cannot change or keep it without a `clone`.
- **`move` gives the function a copy** of all texts in the argument. `mut` is a mistake that says so: a change would be lost.
- An argument beside an `Option` is checked in Blood, and the error names it: `argument "b" must not be null`.
- A NULL result is a flag in `AortaCall`, which C copies to `fcinfo->isnull`.
- There is no `Cell` for reading: a handle's `to_vec` makes elements with the pure trait `Element`. For writing there is `IntoCell`, the `IntoDatum` of 3.3.

**For the glue: a type that has no row above.** Every type the runtime knows implements `Shaped`, `Element` and `IntoCell`, so one form serves all of them:

| Direction | Blood makes |
|---|---|
| a parameter or column, not NULL | `aorta.value<T>(cx, d)` of the datum. C has to fetch nothing |
| a result, column or parameter for Postgres | `aorta.word_of(x)?`, an `Option<u64>`: the datum, made in the current context, or `.None` for NULL |

`uuid` (`std.Uuid`), `Date`, `Time`, `Timestamp`, `TimestampTz` and `Interval` cross this way. For the four that are one number, `[T]` works as for `[i64]`.

Two spellings that Blood refuses, and what to write:

| Refused | Write | Why |
|---|---|---|
| `fn f(s: str)` and `s.clone()` kept in a result or an error | `s: view str` and `s.to_owned()`, or `"$s"` | A clone of a lent text is still lent (`view_escapes`) |
| `[w.clone() for w in s.split(" ")]` as a result | `[w.to_owned() for w in std.text.split_views(s, " ")]` | the same |

## 4. Ownership in place of lifetimes

### 4.1 Handles

```blood
@derive(Copy) pub struct Text { priv d: u64, priv at: view Context }
@derive(Copy) pub struct Array<T> { priv d: u64, priv at: view Context }
```

`d` is the datum exactly as Postgres passed it. `at` is never read; it makes the value a borrower. 00 defines the anchor and lists what the checker rejects.

**A handle is `Copy`.** 00 sketches `Text` without it, and its example returns `move a`. Without `Copy`, `Rows<(i64, Text)>`, `Option<Text>` and `Vec<Text>` do not work in generic library code. Copying a handle copies two words and extends no lifetime, because each copy borrows the same lender. Things that must be released, such as contexts and connections, stay `linear`, and values still being written are not `Copy` either (4.5).

**A method that lends takes its handle by `move`.** For a `Copy` handle that is a copy, and callers write nothing extra:

```blood
pub fn Text.as_str(move t: Text) -> view str from { t } needs { Mem } fails { Error }
```

The view then borrows from what `t` borrows from. Without `move` it borrows the variable that holds `t`, and `let name = row.text("name")?` followed by returning `name.as_str()?` is refused. The layer mints from the anchor, `lend_str(t.at, ..)`, for the same reason. Signatures in this document that show `t: Text` with `from { t }` mean this form.

### 4.2 pgrx's lifetimes, and what replaces them

| pgrx | Aorta | Difference |
|---|---|---|
| `&'a str` argument tied to the `fcinfo` | `str` parameter | Same cost. No lifetime to write. |
| `Array<'a, T>`, `PgHeapTuple<'a, _>` | `Array<T>`, `Tuple` with an anchor field | The lender is a value, so a child context can be one. |
| `Datum<'src>` | not in the safe API; `t.datum()` gives a bare word | Going back requires `std.Unsafe` and a context: `Text.from_datum(cx, d)`. |
| `PgBox<T, AllocatedBy>` | `cx.alloc_pod(v) -> view T from { cx }`, or raw `MutPtr<T>` | Nothing is freed one value at a time. |
| `PgVarlena<T>`: copies into Rust since 0.20 | `view T` for fixed, flat view for flat | 0 copies instead of 1. |
| `'static` escapes, a source of the unsound safe APIs that 0.20 removed | none | `from { cx }` cannot name a longer lifetime than the lender's. |
| `Vec<Option<T>>` | `Array<T>` or `Vec<Option<T>>` | The author chooses; the second copies. |
| `current_context` allocation inside `IntoDatum` | glue allocates in `cx` | No hidden ambient allocation. |

Where this is weaker than Rust: Blood's own documentation calls its ownership checker incomplete, handles carry no variance, and nothing connects a raw pointer to its memory. The rejection suite is the evidence we have, and 00 already says to describe anchors as "catches", not "guarantees".

### 4.3 Reading a value after its lender is gone

The checker is field-sensitive: reading a plain field of a handle after its context is deleted is accepted; using the whole handle is not (CHECKED). `priv` fields can only be read inside `aorta`, but handle code must never offer an accessor that depends on contents without borrowing the handle.

### 4.4 What safe author code can mint

Service operations cannot be generic, and only code holding `std.Unsafe` can turn an address into a view. So:

| View | From glue, as a parameter | From a safe call in a body |
|---|---|---|
| `view str`, `[u8]` | yes | `t.as_str()?`, `b.as_bytes()?` |
| `[i16]`, `[i32]`, `[i64]`, `[f32]`, `[f64]`, `[bool]`, `[Oid]` | yes | named: `a.f64s()?`, `a.i32s()?`, ... |
| `[P]`, `view P` for an author's `@pg.type` | yes | **no**; use `a.get(i)?`, which copies one element, or raw code |

This gap closes if Blood allows generic service operations. Proposed upstream as U9.

### 4.5 What can move or overwrite memory under a view

Two rules, each with a rejection program and a control that shows the weak form being accepted:

1. **A method that moves, frees or overwrites memory passes its handle `mut` to a service operation, or writes one of its fields.** The word `mut` alone does nothing. A method that called `repalloc` through a raw address and wrote no field left the old view usable (CHECKED).
2. **A value that can be written is not `Copy`.** `mut` protects only the copy it is given. With a `Copy` array handle, a view taken through one copy survives a write through another (CHECKED).

| Type | What disturbs a view | How the view ends |
|---|---|---|
| `TextBuilder`, `ByteaBuilder`, `FlatBuilder`, `ArrayBuilder`, `TupleBuilder` | growth moves the block; `set_at` overwrites it | not `Copy`; every writing method passes `mut b` to `Mem`; `finish` moves it |
| `NewArray<T>` | `set`, `fill` | the same |
| `Expanded<T>` | an append may move the elements | linear; every writing method passes `mut` to `Mem` |
| `Rows<T>` | the row context is reset by each `push` | lends nothing |
| `Held<T>` | `take` moves the value out | glue only; lends nothing |
| Detoasted copies | nothing: one is never freed or reused before its context ends | with the context |
| `Text`, `Array<T>`, `Tuple`, `Jsonb`, `Range<T>`, `FlatRef` | nothing: read-only. `Tuple.with` makes a new tuple. | with the context |

05's batches, slots and connections follow the same rules.

## 5. Reading varlena values

### 5.1 The four forms

| Form on arrival | Test | `str`, `[u8]`, own types without `[T]` | `[T]`, own types with it |
|---|---|---|---|
| 4-byte header, inline | nothrow | 0 copies | 0 copies |
| 1-byte header | nothrow | 0 copies; contents may be unaligned | 1 copy, at most 126 bytes, to align |
| compressed, inline | guarded detoast | 1 (decompression) | 1 |
| external | guarded detoast | 1, or 2 if also compressed; plus buffer reads | same |
| expanded object | guarded flatten, or read in place | as section 8.3 | as section 8.3 |

The varlena macros for the first two are nothrow wrappers: no guard, no palloc (RAN). `aorta` lends the bytes through the slot of 00 section 4.4. Detoasting is a guarded call and allocates in the argument's context.

Small arrays read from a table usually arrive with a 1-byte header, because `array` types have `extended` storage. A two-element `float8[]` from a tuple therefore costs a small copy in Aorta, as it does in C.

### 5.2 `str` or `Text`

```blood
@pg.fn(name: "slen", immutable)
pub fn slen(s: str) -> i64 { s.len().to_i64() }                 // reads all of it, no effects

@pg.fn(name: "newer", immutable)
pub fn newer(cx: aorta.Context, a: aorta.Text, b: aorta.Text, pick_b: bool) -> aorta.Text from { cx, a, b } {
    if pick_b { b } else { a }                                  // returns one, reads neither
}
```

Use `str` unless you have a reason not to. It is the fastest form (section 12), a function that takes it is pure and can be tested without a server, and it avoids a Blood limitation: iterating `split` or `split_views` over a `view str` obtained inside the same body is refused. Passing the view to a function with a `str` parameter works and copies nothing. Inside it, `split` still copies each part into an owned `str`; `split_views` copies none.

Methods on `Text`; `Bytea` has the same with `as_bytes`:

| Method | Cost |
|---|---|
| `t.as_str()? -> view str from { t }` | as 5.1. **Each call detoasts again** if the value is toasted. |
| `t.inline(cx)? -> Text from { cx, t }` | detoasts once and returns a handle to the result; returns `t` itself if already inline |
| `t.size()? -> u64` | reads the header or TOAST pointer only (`toast_raw_datum_size`) |
| `t.stored_len()? -> u64` | header only (`toast_datum_size`) |
| `t.slice(cx, from, len)? -> Text from { cx }` | 1 copy of the slice. For external uncompressed values it fetches only the chunks needed. |
| `t.prefix_str(cx, n)? -> Text from { cx }` | as `slice`, trimmed to a character boundary with `pg_mbcliplen` |
| `t.to_owned()? -> str` | 5.1 plus 1 |
| `t.copy_to(cx)? -> Text from { cx }` | 1 copy, as it is stored |
| `t.varchar()`, `t.bpchar()`, and `v.text()` back | none |
| `t.datum() -> pgsys.Datum` | none; for raw calls |

`Text.slice` counts characters, from 0, and gives a `Text`; `Bytea.slice` counts bytes. `stored_len` and `prefix_str` are not built. A `Text` has `as_str()?.to_owned()` for `to_owned`.

Three traps for authors, documented with examples:

- A loop that calls `as_str()` on a toasted value detoasts each time. `aorta check` warns when `as_str` is called on a parameter inside a loop.
- To keep a borrowed string, write `w.to_owned()`. For a parameter written `w: str`, `w.clone()` is rejected as an escape when the caller passed a view; declare it `w: view str` and use `to_owned()` (CHECKED).
- To read the bytes of a string, pass it where `[u8]` is expected. `std.bytes.of_str` copies it.

### 5.3 Encoding

A Blood `str` promises UTF-8.

| Server encoding | `str` parameter or `as_str()` | `str` result |
|---|---|---|
| `UTF8` | 0 copies. Postgres validated it on input. | 1 copy into the result |
| any other named encoding, contents all ASCII | 0 copies, after a scan. Every server encoding is an ASCII superset. | 1 |
| any other named encoding | 1 copy: `pg_server_to_any` | 2: convert, then copy; `22P05` if a character has no equivalent |
| `SQL_ASCII` | 0 copies if valid UTF-8, checked by a scan; otherwise error `22021` | 1 |

A result containing a NUL byte is an error `22021`; Postgres text cannot hold one. The scan is one `memchr`.

A broken C extension can store invalid UTF-8 in a `text` column of a UTF-8 database. We trust the type, as pgrx does. Blood then gives a wrong answer or traps, and does not read past the end (RAN, TYPES-P13: 160,000 calls on random bytes that ended at an unreadable page). Decoding scalars, slicing and trimming can trap; splitting, grapheme counting, width, case folding and formatting did not.

`cstring` parameters are `view str` up to the NUL, with the same rules. `name` is a 64-byte field read up to its NUL.

## 6. Building results

### 6.1 Copies

| Author returns | Copies after the author's own work |
|---|---|
| the argument handle, or all of an argument as a view or a struct of views | 0 |
| a handle to something in `cx` | 0 |
| a finished builder | 0 |
| `str`, `Vec<u8>`, `Vec<T>`, a struct that owns its fields | 1: one `memcpy` into palloc memory |
| a part of an argument, as `view str`, `[u8]` or a struct of views | 1, the same. Blood makes nothing of its own |
| a by-value type | 0 |
| a `Pod` struct | 1, of its size |

Blood's heap and `palloc` are different allocators, so 02's rule stands: a `Vec` can never become a datum.

### 6.2 Builders

```blood
pub fn initials(cx: aorta.Context, t: aorta.Text) -> aorta.Text from { cx } needs { aorta.Mem } fails { aorta.Error } {
    let b = cx.text_builder(16)?
    add_words(mut b, t.as_str()?)?
    b.finish()?
}
fn add_words(mut b: aorta.TextBuilder, s: str) needs { aorta.Mem } fails { aorta.Error } {
    for w in s.split(" ") { if w.len() > 0 { b.push(w)? } }
}
```

Built in `build.blood`. The split into two functions is needed because of the `view str` limitation in 5.2.

```blood
pub struct TextBuilder { .. }      // not Copy; it holds the address, the length and a view of the context
pub fn TextBuilder.finish(move b: TextBuilder) -> Text from { b } needs { Mem } fails { Error }
```

The two details that matter:

- **The builder keeps the anchor.** A version whose `finish(cx, b)` took the context a second time let a value built in a child context be returned as the parent's. The checker accepted it. With the anchor in the builder the same program is `view_escapes` (CHECKED, both).
- **`finish` moves the builder**, so writing afterwards is `use_after_move` (CHECKED).

The memory is one palloc chunk with a 4-byte header, grown with `repalloc`, so growth may move data: amortized at most about one extra copy, and none if the capacity was right. `finish` writes the length. The limit is 1 GB minus the header, error `54000`.

| Builder | Makes | Operations |
|---|---|---|
| `cx.text_builder(room)?` | `text`; `.varchar()` of the result for the others | `push(str)?`, `push_int(i64)?`, `len()`, `finish()?` |
| `cx.bytea_builder(room)?` | `bytea` | `push([u8])?`, `set_at(from, bytes)` for a length that is known later, `len()`, `finish()` |
| `cx.new_array<T>(n)?` | an array of `T`, all zero at first, no NULLs | `fill() { out => .. }?`, `finish()` |
| `Path.builder(cx, room)?` | a type of the author's that is a struct of views | a method for each field, `finish()?` (9.2) |
| `TupleBuilder` | composites; not built | section 7.6 |

`T` is `bool`, `i16`, `i32`, `i64`, `f32`, `f64`, `Oid`, `Date`, `Timestamp` or `TimestampTz`. Other arrays, and arrays with NULLs, are written as `Vec<Option<T>>`: elements such as `Text` are handles in it, so their bytes are copied once.

`finish` of a text can fail: it refuses a zero byte, and converts where the server is not UTF-8, which costs a copy.

`str` passed to a builder is copied straight into the result, so `b.push("$name: $n")` costs one temporary. `push_int` avoids it.

### 6.3 Writing through a slice

Blood will not let a slice made from a raw pointer be written: no loan tracks the memory. Two ways exist.

**Positional writes**, `MutPtr.write_at` after a bounds check. The builders use them. For arrays they took about as long as building a `Vec` and copying it (below), so `NewArray` has no `set`: a sparse write is `out.fill() { x => x[i] = v }`.

**A borrowed `Vec` header.** An empty `Vec<T>` is `{ ptr, len, cap }`, as Blood's language guide documents. The library aims those three words at the palloc block, lends `view_of_mut()` to the author's closure and resets the words to zero in a `defer` before the `Vec` is dropped. The library must hold that `Vec` as `mut` while it does so: through a shared borrow Blood remembered the old words, and freed Postgres's memory (RAN).

```blood
pub fn vadd(cx: aorta.Context, a: [f64], b: [f64]) -> aorta.Array<f64> from { cx } needs { aorta.Mem } fails { aorta.Error } {
    if a.len() != b.len() { fail aorta.Error.new(aorta.ARRAY_SUBSCRIPT, "length mismatch") }
    let r = cx.new_array<f64>(a.len())?
    r.fill() { out => for i in 0..a.len() { out[i] = a[i] + b[i] } }?
    r.finish()
}
```

A service has no generic operations, and a trait cannot need one. So the service lends a `Window`, an enum with one case for each element type, and the trait `Flat` packs and unpacks it. The author gets an ordinary `mut [T]`, which vectorizes and works with any function that takes one. The closure sees only a slice, so it cannot `push` past the end. It depends on a layout the guide describes but does not promise. `MutPtr.view_mut(len)` in Blood (U6 in 00) would replace the trick.

**`fill` is in 1.0** (TYPES-P14). On release servers (Linux x86-64, 15 to 19, 1,000 elements) positional writes took 0.74 ns per element, the lent slice 0.21 and C 0.21. Calls into Aorta should cost what C costs, and only the slice does.

What is known about `fill`:

- The runtime's tests check the layout, on every major and platform. If Blood changes it they fail, and `fill` can become a temporary `Vec` plus one copy without a change to author code.
- A trap inside skips the `defer`. The window then leaks with a foreign pointer in it. Nothing frees it, so this leaks a few dozen bytes and is not a double free (RAN: the backend survived).
- `new_array` must zero the memory first, for this and for positional writes, so a partly filled array never shows old contents.

A one-call form, `cx.f64s(n) { out => ... }`, which allocated and filled and returned, was refused by the build with `BorrowedReturn` when the closure captured borrowed arguments. Hence two steps.

## 7. Built-in types

### 7.1 Mapping table

"In" is Postgres to Blood, "out" is Blood to Postgres. Copy counts exclude detoasting, which section 5.1 adds to every varlena row marked **V**. "0*" means zero when stored with a 4-byte header, else one small copy for alignment.

| SQL type | Blood type | Pass | In | Out | Why, and notes |
|---|---|---|---|---|---|
| `bool` | `bool` | Bits | 0 | 0 | by value |
| `"char"` | `i8` | Bits | 0 | 0 | sign-extended on both paths |
| `int2`, `int4`, `int8` | `i16`, `i32`, `i64` | Bits | 0 | 0 | by value |
| `oid`, `regclass`, `regtype`, `regproc`, other `reg*` | `Oid`, `RegClass`, ... | Bits | 0 | 0 | one-field `u32` structs; not interchangeable |
| `oid8` (19) | `Oid8` | Bits | 0 | 0 | absent before 19, so gated |
| `xid`, `cid` | `Xid`, `Cid` | Bits | 0 | 0 | |
| `xid8`, `pg_lsn` | `FullXid`, `Lsn` | Bits | 0 | 0 | `u64` |
| `float4`, `float8` | `f32`, `f64` | Bits | 0 | 0 | bit cast, NaN payload kept |
| `money` | `Money` | Bits | 0 | 0 | `i64` in units of `lc_monetary` |
| `date`, `time` | `Date`, `Time` | Bits | 0 | 0 | 7.2 |
| `timestamp`, `timestamptz` | `Timestamp`, `TimestampTz` | Bits | 0 | 0 | 7.2 |
| `timetz` | `TimeTz` | Fixed | 1 | 1 | 12 bytes; a Blood struct would be 16 |
| `interval` | `Interval`, `view Interval` | Pod | 0 | 1 | 16 bytes, same layout |
| `uuid` | `std.Uuid` | Fixed | 1 | 1 | big-endian and possibly unaligned |
| `text`, `varchar` | `str`, `Text` | Str, Handle | **V** 0 | `str` 1, handle or builder 0 | UTF-8 server; else 5.3 |
| `char(n)` | `str`, `BpChar` | Str, Handle | **V** 0 | 1 / 0 | padding is included; `trimmed()` is a view |
| `name` | `str`, `Name` | Str, Fixed | 0 | 1 | over 63 bytes is an error, not truncation |
| `cstring` | `str` | Str | 0 | 1 | I/O functions only |
| `bytea` | `[u8]`, `Bytea` | Bytes, Handle | **V** 0 | `Vec<u8>` 1, builder 0 | |
| `bit`, `varbit` | `Bits` | Handle | **V** 0 | 1 | length plus `[u8]` |
| `numeric` | `Numeric` | Handle | **V** 0 | 0 | opaque; arithmetic through Postgres |
| `numeric` | `Decimal`, `i64`, `str` | Decode | 2 | 2 | 7.4 |
| `json` | `str`, `Json` | Str, Handle | **V** 0 | 1 / 0 | text; `std.json.Cursor` parses it in place |
| `json` | `std.json.Value`, `T: std.Json` | Decode | 1+ | 2 | builds a tree |
| `jsonb` | `Jsonb` | Handle | **V** 0* | 0 | tree walked in place, 7.5 |
| `jsonb` | `std.json.Value`, `T: std.Json` | Decode | 1+ | 2 | |
| `jsonpath`, `tsvector`, `tsquery`, `xml`, `pg_snapshot` | `Opaque<..>` handles | Handle | **V** 0 | 0 | contents through SQL functions or raw code; `TsVector` lexeme iterator is P1 |
| `T[]`, fixed `T`, no nulls | `[T]` | Slice | **V** 0* | `Vec<T>` 1, `new_array` 0 | contiguous and aligned |
| `T[]` | `Array<T>` | Handle | **V** 0*; `get` reads one element | 0 | nulls, dimensions, any element type |
| `T[]` | `Vec<T>`, `Vec<Option<T>>` | Decode | 1 | 1, two if elements are varlena | owned |
| `T[]` | `Expanded<T>`, in the next version | Handle | 0 if already expanded, else 1 | 0 | 8.3 |
| range over fixed `T` | `Range<T>` | Handle | **V** 0*; bounds decoded | 1 | 7.7 |
| multirange | `pgsys.Datum` | Bits | 0 | 0 | 7.7 |
| composite, `record` | `Tuple` | Handle | **V** 0*; varlena columns 0 | builder 1 | 7.6 |
| composite | `@pg.composite` struct | Row | by-value columns 0, `str` 1, `Text` 0 | 1 | |
| `point`, `lseg`, `box`, `line`, `circle`, `macaddr`, `macaddr8`, `timetz`, `tid` | `pgsys.Point`, `LSEG`, `BOX`, `LINE`, `CIRCLE`, `macaddr`, `macaddr8`, `TimeTzADT`, `ItemPointerData` | Fixed | 1 | 1 | the structs of the headers, 7.10 |
| `path`, `polygon`, `bit`, `varbit` | `pgsys.Datum` | Bits | 0 | 0 | |
| `inet`, `cidr` | `Inet` | Handle | **V** 0 | 1 | 7.10 |
| `int2vector`, `oidvector` | `[i16]`, `[Oid]` | Slice | 0* | 1 | |
| enum | `@pg.enum` enum | Label | 0, plus a cached lookup | 0, plus a cached lookup | 7.8 |
| enum not ours | `EnumOid`, `str` | Bits, Decode | 0 / 1 | 0 | label through syscache |
| domain | refined type | as the base type | base | base | 7.8 |
| `anyelement` and family | `Any` | Handle | 0 | 0 | 7.9 |
| `anyarray` and family | `Any`, with `elements` | Handle | 1 word each | 0 | 7.9 |
| `anyrange`, `anymultirange` | `Any` | Handle | 0 | 0 | 7.9 |
| `"any"`, `VARIADIC "any"` | `[Any]` | Handle | 0 | n/a | |
| `internal` | `Internal` | Bits | 0 | 0 | 7.9 |
| `void` | `()` | none | n/a | 0 | |
| `trigger`, `event_trigger` | 05's types | n/a | 0 | 0 | |
| extension base type | author struct | Pod, Handle, Decode | 9 | 9 | |
| other extension's type | `Opaque`, or a hand-written `SqlType` | Handle | 0 | 0 | |

Not planned as safe types: `pg_node_tree`, `pg_ndistinct` and other statistics types, `txid_snapshot`, `refcursor` as anything but `str`. All are reachable raw.

### 7.2 Dates and times

```blood
@derive(Copy, Eq, Ord, Hash) pub struct Date        { pub days: i32 }    // since 2000-01-01
@derive(Copy, Eq, Ord, Hash) pub struct Time        { pub us: i64 }      // since midnight
@derive(Copy, Eq, Ord, Hash) pub struct Timestamp   { pub us: i64 }      // since 2000-01-01, no zone
@derive(Copy, Eq, Ord, Hash) pub struct TimestampTz { pub us: i64 }      // the same, in UTC
@derive(Copy) pub struct Interval { pub us: i64 = 0, pub days: i32 = 0, pub months: i32 = 0 }
```

**Built**, in `fixed.blood`. The fields are public: they are what Postgres stores, and arithmetic on them is ordinary arithmetic.

`std.time.Timestamp` is an `i64` of **nanoseconds** (VERIFIED, `std.sig`), which covers about 1677 to 2262. Postgres covers 4713 BC to 294276 AD in microseconds, and has infinities. Mapping to it directly would fail on valid data, so conversions are explicit:

- `t.to_std() -> Option<std.time.Timestamp>`: `.None` outside the range or for an infinity.
- `Timestamp.from_std(x)`: rounds down to a microsecond.
- `t.is_finite()`, `Timestamp.infinity()`, `Timestamp.minus_infinity()`. The infinities of `Interval`, from 17, are its extreme values and have no name here.
- `Date.to_std() -> Option<std.time.Date>`, `Date.from_std(d)`, and `Timestamp.date()`.
- Anything needing a time zone (`date_trunc`, local fields, formatting) calls Postgres through a guarded wrapper. Blood's own zone data must never be used: results would differ from SQL.
- `Interval` has no `Ord` and no `==`, because `1 month` equals `30 days` in SQL. `interval_cmp` is in `pgapi`.

### 7.3 `Pod` and `Fixed`

A by-reference type can be viewed in place only if the Blood struct has the same size **and** the datum is always aligned for it. Two built-ins fail quietly if treated as `Pod`:

- **`timetz`** is 12 bytes with 8-byte alignment. A Blood `@repr(C)` struct of `i64, i32` is 16 bytes, so a view would read 4 bytes past the end.
- **`uuid`** has `char` alignment, so in a tuple it may start at any address. It is also stored big-endian, while `std.Uuid` is two native `u64`.

A type of 16 bytes is copied out by bytes into two words, and the pure trait `Element` makes the value of them. `uuid` and `interval` are read so. For 16 bytes the copy costs less than a branch.

The generator accepts a type as `Pod` only when its `typlen`, `typalign` and the compiler's size and alignment agree. For built-ins a test compares them with `pg_type` on every major.

### 7.4 `numeric`

`aorta.Numeric` is a handle ([`numeric.blood`](../../runtime/aorta/numeric.blood)).

- **Reading is in place.** `n.read()?` gives the digits over Postgres's own bytes, and `to_i64`, `to_f64` and `text` work them out: no call into Postgres, no allocation for a number that fits. The layout is private to `numeric.c`, but it is on disk in every table and in every `jsonb`, so it cannot change. The `jsonb` reader uses the same code. Tests compare it with what Postgres prints and casts.
- `to_i64` is `.None` for a fraction, NaN, an infinity, and what does not fit. It never rounds.
- **Computing is Postgres's.** `plus`, `minus`, `times`, `over`, `round` and `compare` call the functions behind SQL's operators, with their precision and their errors. So do `cx.numeric(text)?`, `cx.numeric_of(i64)?` and `cx.numeric_of_f64(f64)?`.
- `n.to_owned()?` copies it into an `aorta.OwnedNumeric`, for the state of an aggregate or a cache. `lend(cx)?` gives the handle back.
- `Decimal` of `pkg/decimal` is not connected. It holds far fewer digits.

### 7.5 `json` and `jsonb`

**`json`** is text: `@pg.arg(type: "json") s: view str`, and `returns: "json"` with a `str`. `std.json` reads and writes it.

**`jsonb`** is a binary tree that `pg_upgrade` carries between majors unchanged, and `utils/jsonb.h` describes it. `aorta.Jsonb` is a handle, and reads it in plain Blood over Postgres's own bytes ([`jsonb.blood`](../../runtime/aorta/jsonb.blood)): no call into Postgres for each node, no `std.Unsafe`, nothing parsed, nothing allocated.

```blood
match doc.read()?.get("city")? { .Some(.Text(name)) => .Some(name.to_owned()), _ => .None }
```

- `read` gives an `aorta.Json`: `Null`, `Bool`, `Number`, `Text`, `List` or `Object`. It is an enum, so an author matches on it, and the compiler asks for every case.
- A key is found by halving, in Postgres's order: by length, then by bytes. Text is a view. In a server that is not UTF-8 it is converted, as every text is (5.3).
- Numbers are decoded from the bytes of a `numeric`, which is on disk too: `text()` with all decimals, `to_f64()`, and `to_i64()`, which is `.None` for a fraction.
- Every offset is checked against the length of the value, because that is how Blood reads a slice.
- `part.jsonb(cx)?` makes a value of its own of any part: one copy of a list or an object, and through text for a single value.

- `a.equals(b)?` is `compareJsonbContainers` and `numeric_eq`, and `j.text()?` is `JsonbToCString`. It is not `==`, because Blood's `Eq` can neither fail nor need a service. A comparison in Blood alone would be a second `numeric_eq`.

**Writing** ([`jsonb_new.blood`](../../runtime/aorta/jsonb_new.blood)): `NewObject.put(key, x)` and `NewList.push(x)` take whatever is `IntoJson`, and `cx.jsonb_of(x)?` makes the `jsonb`. An object has only `put` and a list only `push`, so the types refuse a value without a key.

- What is put is copied into a buffer of Blood's, and copied once more for each level that it is nested. This needs no service and cannot fail.
- `jsonb_of` lays the buffer out as a tree of `JsonbValue`, in a context that is deleted afterwards, and calls `pushJsonbValue` once with all of it. That sorts the keys, keeps the last of equal ones and takes parts of other documents apart. It has another signature in 19, so there is a file for each form.
- An `f64` goes through `float8out` and `numeric_in`, as in `to_jsonb`. The cast from `float8` to `numeric` would keep only 15 digits.
- Blood 0.0.19 gives a literal no type where a parameter is generic, so it is `put("n", 5i64)`.
- `cx.jsonb(text)?` calls `jsonb_in` for JSON text, such as `std.json.encode` writes for a struct with `@derive(std.Json)`.

### 7.6 Composites and tuples

`@pg.composite` on a struct makes the type and reads and writes it. A function takes and returns the struct itself, `Option` of it, or a list of it.

- **Fields are matched to columns by name.** So `ALTER TYPE .. ADD ATTRIBUTE` and `DROP ATTRIBUTE` do not shift them. A column that the struct does not know is ignored in an argument and NULL in a result. A field without a column is an error that names it.
- A NULL column for a field that is no `Option` is error `22004`, and names the field.
- The glue has one function for each direction and type, `Order_in` and `Order_out`, which are read with `aorta expand`. They use `aorta.row_in` and `aorta.record_of` ([`rows.blood`](../../runtime/aorta/rows.blood)): `heap_deform_tuple` once for a row, `heap_form_tuple` once for a result.
- Texts in fields are lent (3.5). A list of numbers in a field, such as `Vec<f64>`, is copied: Blood has no lent `Vec`.

**A row whose type is not known when compiling**, `record`, is a `pgsys.Datum` with `@pg.arg(type: "record")`, for the functions of Postgres. `aorta.Tuple` opens it: `columns`, `get`, `set`, `text`, `parse`, and `datum` for the way back ([`tuple.blood`](../../runtime/aorta/tuple.blood)). A value of a column is a `pgsys.Datum`; reading it as a Blood type by name belongs to the next version, with safe SPI.

### 7.7 Ranges

```blood
@derive(Copy) pub enum RangeBound<T> { Unbounded, Inclusive(T), Exclusive(T) }
@derive(Copy) pub enum RangeOf<T> { Empty, Span { lower: RangeBound<T>, upper: RangeBound<T> } }
```

- `aorta.Range<T>` is a handle for `T` = `i32`, `i64`, `aorta.Numeric`, `Date`, `Timestamp` and `TimestampTz`. Each names one SQL type, from `int4range` to `tstzrange`.
- **`r.read()?` gives the bounds**, read in place, by the layout in `rangetypes.h`. A `Numeric` in them is a handle into the range. No look into a cache of Postgres, which `range_deserialize` needs.
- **`cx.range(lower, upper)?` and `cx.empty_range()?` make one** with `make_range`, so Postgres checks the bounds and applies the canonical form: `[1,3]` over `int4` comes back as `[1,4)`.
- `make_range` has one parameter more from 16 on. The runtime has a file for each form (`range_to15.blood`, `range_from16.blood`), and the generator takes the one that fits.
- Multiranges are a `pgsys.Datum`. So are ranges of other types.

### 7.8 Enums and domains

**Enums.** SQL values are OIDs that differ in each database, so the glue goes by the label: `label_in` finds the label of an OID in Postgres's catalog cache, and a `match` in the glue gives the variant. The way back asks the cache for the OID of a label. There is no map of our own to keep up to date, and nothing to invalidate.

- A label in the database without a variant, after `ALTER TYPE .. ADD VALUE`, is error `22P02` with the label. A variant with `@pg.other` takes it, and can hold the label as a `str`.
- A value added in the current transaction cannot be used before it commits. Postgres raises that itself.

**Domains.** The value has the form of the base type, and Postgres checks it before a function gets it. The glue makes the refined type with `T.check`, because its constructor would trap: a value that SQL lets through and Blood does not is error `23514`.

A result needs no check in the glue: a refined value has passed the Blood rule. Postgres trusts a C function that returns a domain, so where `check:` in SQL is stricter than the rule in Blood, nothing catches the difference. Keep the two the same, which is the reason to have both on one line. An option that skips a check, `trust_domain`, was planned and has nothing to skip.

### 7.9 Polymorphic and `internal`

- **`@pg.arg(type: "anyelement") x: pgsys.Datum`** takes a value of any type, and `returns: "anyelement"` gives one back. A `pgsys.Datum` is a bare word. The author reads it with `pgsys`, for example with `get_fn_expr_argtype`. A `pgsys.Datum` without a type is a mistake at its line.
- **`internal` is `std.ffi.MutPtr<T>`**, as an argument and as a result. Postgres has these for the functions that its own parts call: index support, planner support, subscripts, statistics. SQL cannot call a function with such an argument, so it is safe that the address is not checked.
- **`std.ffi.MutPtr<pgsys.FunctionCallInfoBaseData>` is the call itself**, and no argument in SQL. A window function needs it.
- `runtime/tests/src/inward.blood` has a GIN class, a planner support function and a window function in this form.
- **What Postgres gets by pointer is made with the context**: `cx.place(x)?` for a struct, `cx.place_all(xs)?` for a list, `cx.zeroed<T>()?` for one that Postgres fills. The functions of [`bloodstore`](../../examples/bloodstore) for GIN and GiST use them.

**`aorta.Any`** is a value with its type: `x: aorta.Any` is SQL's `"any"`, and `@pg.arg(type: "anyelement") x: aorta.Any` one of the polymorphic types. `get` compares the type and says both names if they differ. It asks Postgres for the type once for each argument, so a function that does not want to know takes a `pgsys.Datum`. `a.elements()?` takes an `anyarray` apart, so there is no type `AnyArray`.

Blood generics do not become SQL polymorphism. A generic Blood function needs one `@pg.fn` for each SQL type.

### 7.10 Structs of the headers, and addresses

- **A type of a fixed size that has a struct in Postgres's headers is that struct**: `p: pgsys.Point`, with `p.x` and `p.y`. It is copied. SQL stores 12 bytes of a `timetz` and the struct has 16, so its two fields are read one by one.
- **`aorta.Inet`** is SQL's `inet`: `address()` gives the 4 or 16 bytes and `bits()` the length of the network, both read in place; `text(cx)` is what SQL writes. `cx.inet(text)?` makes one, `cx.cidr(text)?` one that is a `cidr`, for `@pg.fn(returns: "cidr")`. SQL passes a `cidr` for an `inet` by itself. There is no arithmetic: Postgres has it in SQL.
- `bit`, `varbit`, `path`, `polygon` and multiranges are a `pgsys.Datum` with `@pg.arg(type: ..)`.

## 8. Arrays

### 8.1 `[T]`

Given when the array has no nulls and `T` is `Bits` or `Pod`. Multidimensional arrays arrive flattened in storage order; take `Array<T>` to see dimensions. A `[bool]` is one byte per element, as in Postgres. The null bitmap is only consulted if present, so an array with a bitmap and no actual nulls passes.

For `T` by reference and variable in length, such as `text[]`, `[str]` and `[Option<str>]` are lists of lent texts: one allocation of 24 bytes for each element, and the texts stay in the array. `aorta.Walk` finds them, and needs no aligned address for it, so a short array in a row is not copied either. `Array<Text>` with `each` is there for more than one dimension.

### 8.2 `Array<T>`

Built, in `array.blood`, for every type of 3.5 except `[u8]`, which is `Bytea` here:

```blood
a.len()?   a.dims()? -> [i32] from { a }   a.lower_bounds()?   a.inline(cx)?
a.get(i)? -> Option<T> from { a }                    // .None for NULL and past the end
a.each() { x => ... }?                               // Option<T>, in the order they are stored
a.to_vec()? -> Vec<Option<T>> from { a }             // one pass, `Text` elements left in place
```

`get(i)` on elements of a fixed size without NULLs is an index. Otherwise finding element `i` means walking from the start, and a loop over `get` is quadratic: that is what `each` is for. Of a compressed array each call here fetches again, so `inline` it first if you make several.

### 8.3 Expanded arrays

PL/pgSQL keeps array variables expanded. Passing one to a function that detoasts flattens it, one full copy per call, so a loop calling `f(arr, i)` is quadratic. That is an old performance bug in many extensions.

```blood
pub fn append(cx: aorta.Context, move xs: aorta.Expanded<f64>, x: f64) -> aorta.Expanded<f64> from { cx } ..
```

- `[T]` and `Array<T>` parameters detect an expanded datum and read `dvalues` when it is present and the elements are by value with 8 bytes, or `fvalue` when the flat form is cached. Otherwise they flatten. For `[f64]`: 0 copies, also after PL/pgSQL has assigned an element (RAN, 1,000 calls). **For `[i32]` and other narrow types, every call after such an assignment flattens the array** (RAN: 1,000 calls, 1,000 copies), because an expanded array keeps each element as an 8-byte datum.
- `Expanded<T>` is linear and requires a read-write pointer. If the caller passed read-only, `DatumGetExpandedArray` copies once and the function owns that copy.
- Returning it passes the read-write pointer. **Whether `x := f(x, ..)` then works in place depends on the major** (RAN, 10,000 appends). On 15 to 17, PL/pgSQL gives a read-write pointer only to `array_append` and `array_prepend` (VERIFIED, `exec_check_rw_parameter` in `pl_exec.c`), so an extension's function copies the array on every call and the loop is quadratic. From 18 it copied at most once, with no support function, because the variable was local and mentioned once. For other cases on 18, an extension can supply a support function for `SupportRequestModifyInPlace`; 05 owns support functions.

Expanded objects of an author's own belong to the next version.

## 9. Custom types

### 9.1 Storage classes

| Class | Declared as | SQL | Copies when read | Use for |
|---|---|---|---|---|
| **of views** | `@pg.type(owned: NewX) @derive(Copy)` on a struct with numbers, `view str` and `[T]` | `variable`, `extended` | none | anything with text or lists |
| **fixed** | `@pg.type @repr(C) @derive(Copy)` on a struct of numbers without padding | `INTERNALLENGTH = n`, `plain` | none | points, ids, small records |
| **packed** | `@pg.type @derive(bind.Pack)` on any struct | `variable`, `extended` | all of it, at every use | maps, recursive types |

A struct of views is the default, and what a mistake in one of the others points to. `packed` corresponds to pgrx's CBOR storage. The author has to name it, because it costs work on every call. That `bind.Pack` writes the same bytes on every platform and Blood version is ASSUMED (TYPES-P10).

A byte before the fields says which form a value has. Changing the struct after values are stored is the author's responsibility, as with any base type.

### 9.2 Types that are read in place

```blood
@pg.type(owned: NewPath) @pg.ordered @pg.hashed
@derive(Copy) pub struct Path { pub closed: bool, pub xs: [f64], pub name: view str }
pub struct NewPath { pub closed: bool, pub xs: Vec<f64>, pub name: str }
impl aorta.Parse for NewPath { fn parse(text: str) -> NewPath fails { aorta.Error } { .. } }
impl aorta.Print for Path { fn print(p: Path) -> str { .. } }

@pg.fn(immutable, parallel_safe)
pub fn longest(p: Path) -> f64 { .. p.xs[i] .. }
@pg.fn(immutable, parallel_safe)
pub fn doubled(p: Path) -> NewPath { NewPath { xs: [x * 2.0 for x in p.xs], name: p.name.to_owned(), closed: p.closed } }
```

- **Two structs, one type in SQL.** Blood has no type that is either a view or owned, so the two are named apart. A function takes a `Path`, which costs nothing. It returns a `Path` or a `NewPath`. A `NewPath` as a parameter is a mistake that says to take a `Path`.
- **Fields** are numbers, `bool`, dates and times, `Uuid`, `view str`, `[T]` of these except `bool`, an `Option` of any of them, and structs of such fields. Anything else is a mistake at the field that says what to write.
- **Order, equality and hash** are of the fields, in their order. aorta writes them. `impl std.Ord for Path` replaces the order; `@pg.hashed` then needs an `aorta.HashKey`.
- **`Path.from_datum(cx, d)`** is there for code that holds a `pgsys.Datum`, such as an index method. `Path.stored_from_datum(cx, d)` gives an `aorta.Stored<Path>`. Both are made for packages with `ffi: Ffi {}`.

**The stored form.** After Postgres's header:

| | |
|---|---|
| 1 byte | which form it is: 2 |
| the numbers | one after another, without gaps. An `Option` has a byte before it |
| 4 bytes for each text or list but the last | how many bytes it has |
| the texts and lists | one after another, each list at a multiple of the size of its numbers |

So every field is found without reading another. Numbers are read from any address. Lists are lent as they lie, so they must be aligned. The type has the alignment `int4`, or `double` if a list has numbers of 8 bytes.

**A short header** (one byte) puts a value at an odd address. A type without lists of larger numbers does not care, and is read where it lies. For one with such lists, the glue uses `PG_GETARG_VARLENA_P`, which copies a value with a short header to an aligned place: at most 126 bytes, and what most functions in C do with every argument. An author who wants to avoid it stores small numbers in a `[u8]`, as `bloodstore` does with its lengths.

**Making a value in place.** A function that returns a `NewPath` makes each text and list in Blood's heap, and the glue copies them into one palloc'd value. To save that, aorta makes a `PathBuilder`:

```blood
let b = Path.builder(cx, room)?
b.xs_in_place(n) { xs => for i in 0..n { xs[i] = .. } }?
b.name(first)?
b.name(second)?
b.closed(true)?
b.finish()?                      // an aorta.Made<Path>, which is a `path` in SQL
```

- **One palloc, no heap.** `room` is a guess at the bytes of all texts and lists; one that is too low costs a `repalloc`.
- **A method for each field**, so a text stays a text and a number has its type. Those for texts and lists add to the field. They lie behind each other, so they are written in the order of the fields: one that comes too late is an assertion, `XX000`. The numbers have a fixed place and can be set at any time. A field that is not written is 0, empty or `.None`.
- **`xs_in_place(n)`** lends `n` new elements as a `mut [f64]` (6.3). It is for lists with small elements: a call for each number costs more than the copy that it saves.
- **What it gains** depends on the size. With maps of five pairs `||` takes as long as with a copy (323 and 325 ms for a million). With 60 pairs of 35 bytes it takes 119 ms instead of 131 for 100,000, and hstore 118. RAN: Debian x86-64, Postgres 18.
- **Values of a megabyte** cost page faults, which has nothing to do with Blood: glibc gives a freed block of that size back to the kernel, and gets it anew for the next row. In 200 `||` of 1 MB that is 91,200 faults and 50 of 85 ms, the same number as with hstore.

**An argument that comes back unchanged** is returned as it is. The glue compares addresses and numbers, not contents: the texts and lists of the result must be those of the argument, at their places. That holds for `view str` and `[u8]` too.

**Damaged values.** The form, and the place and length of every text and list, are compared with the size of the value when it is opened: two comparisons for each field, whatever its size. What does not fit is `XX001`. RAN: a value with single bytes changed, and one cut short at every length. They cost about 8 ns for a `bloodstore`, which has two such fields: a million `->` took 178 ms with them and 170 without, on Debian x86-64 with Postgres 18. What an author stores inside a list, such as offsets into a text, is the author's to check; a bad one traps in a slice, which is an ERROR.

**Large values.** A field can only be a view of something that is in memory, so a parameter `p: Path` fetches a value that Postgres keeps outside its row, all of it, once. `p: aorta.Stored<Path>` does not:

```blood
@pg.fn(immutable, parallel_safe)
pub fn name_starts(cx: aorta.Context, p: aorta.Stored<Path>) -> Option<view str> from { cx, p } needs { aorta.Mem } fails { aorta.Error } {
    if p.head.closed { .None } else { .Some(p.text(cx, 0, 8)?) }
}
```

- `p.head` is a `Path` whose last text or bytes are empty. All fields before that are read, and so fetched.
- `p.len()` is the length of the last field, and `p.text(cx, from, len)` or `p.bytes(..)` a piece of it. Only a type that ends in a `view str` has `text`, and only one that ends in a `[u8]` has `bytes`. One that ends in anything else cannot be a `Stored`, and aorta says so.
- A value that is in the row is read there: nothing is fetched or copied, and a piece is only a slice.
- 2,000 bytes are fetched at first, which is what Postgres keeps in one piece. If the fields before the last need more, that much is fetched.
- With `lz4`, Postgres decompresses the whole value for any piece of it, so it is done once and kept.

So the order of fields matters for a type that is searched: what the search needs first, the bulk last.

### 9.3 Text and binary I/O

A struct of views has these four, each with one function, because what makes a value is another struct: `aorta.Parse` and `aorta.Recv` for the one that owns its fields, `aorta.Print` and `aorta.Send` for the one of views. Types of the other classes have both directions in one trait:

```blood
pub trait InOut {
    fn parse(text: str) -> Self fails { Error };
    fn print(x: Self) -> str;
}
pub trait Binary {
    fn send(x: Self) -> Vec<u8>;
    fn recv(b: [u8]) -> Self fails { Error };
}
```

- Both are pure, so both can be tested without a server.
- An error of `parse` is what a user sees for a bad literal: `fail aorta.bad_input("version", text)` has the words of Postgres. It is a soft error on 16 and later (02, section 3.2), so `pg_input_is_valid` works.
- A type with `impl aorta.Binary` gets `RECEIVE` and `SEND`. No word in the annotation is needed. By custom, integers are big-endian.
- `parse` takes a `str`, which is lent.
- **A modifier**, as in `vec(3)`, is `impl aorta.Modified`, for a struct of views on the struct that owns its fields. No word in the annotation is needed. `modifier` makes a number of the words in the parentheses, `words` writes them again, and `fit` makes a value fit or fails. aorta writes `vec_typmod_in`, `vec_typmod_out`, and `vec_fit` with the cast from `vec` to `vec` that Postgres applies when a column has a modifier. Input functions call `fit` too. A value without a modifier costs one comparison. `fit` gets a value of its own, so a cast copies: `runtime/tests/src/modifiers.blood`.
- **Subscripts and statistics.** `@pg.type(subscript: f, analyze: g)` name functions with an `internal` argument (7.9). `f` returns a `pgsys.SubscriptRoutines` that `pgapi.SubscriptRoutines_table.fill` has filled with the author's layers: `runtime/tests/src/subscripts.blood` is a complete one, with its errors.

### 9.4 Comparison and hashing

All comparison functions come from one, `aorta.compare` over the author's `std.Ord`. What `Ord` calls unordered, such as NaN, comes last and equals itself, as Postgres orders `float8`.

**What is hashed** must never change, because hash indexes and partitions keep it. `std.Hash` promises nothing of that kind. So the glue hashes bytes with Postgres's own `hash_bytes` and `hash_bytes_extended`:

- A struct of views hashes the stored bytes, or if it has fractions, its fields as in the next point.
- For a type with a derived `Ord` over plain fields, `aorta` writes which bytes: all fields in their order, `-0.0` as `0.0`, and every NaN as one.
- For another type the author says it: `impl aorta.HashKey for Label { fn key(l: Label) -> Vec<u8> { .. } }`. Values that are equal in SQL must have equal keys. Without it, `@pg.hashed` is a mistake at its line.

A trait of our own with a hasher in Blood was planned, `StableHash`. Postgres's functions are the same bytes with less code.

**Classes for GIN, GiST, SP-GiST and BRIN** are written with `@pg.fn` functions that have `internal` arguments, and a `CREATE OPERATOR CLASS` in `@pg.sql` that `requires` them. [`examples/bloodstore`](../../examples/bloodstore) has a GIN and a GiST class. A test with `amvalidate` says whether a class is complete and its functions have the right types. Why there is no annotation for it: 04, section 7.1.

## 10. Calls

### 10.1 The calling convention

Version 1 only. 04 owns the entry point. Two things here:

- **Collation.** A parameter `c: aorta.Collation` is no argument in SQL, like a `Context`. It holds `fncollation` of the call, for a function, a set, and each function of an aggregate. `c.compare(a, b)?` is `varstr_cmp`, so the order, equality under a collation that is not deterministic, and the error when Postgres could not decide are its own. `f.collated(c.oid)` passes it on. A trigger is called without one. Blood's `str` order is by bytes, which is the `C` collation.
- **Context.** `cx` is the per-call context, short-lived. Do not free into it.

### 10.2 Defaults, named and variadic arguments

```blood
@pg.fn(name: "clamp", immutable)
pub fn clamp(x: f64, @pg.arg(default: "0") lo: f64, @pg.arg(default: "1") hi: f64) -> f64 { ... }

@pg.fn(name: "join_all", immutable)
pub fn join_all(sep: str, @pg.arg(variadic) parts: aorta.Array<aorta.Text>) -> str needs { aorta.Mem } fails { aorta.Error } { ... }
```

- Defaults are SQL text, evaluated by Postgres. The function receives a value and cannot tell a default from an explicit argument. Blood's own parameter defaults are not used: they would not be visible in SQL. If a Blood default is present on an annotated parameter, that is an error that suggests `@pg.arg`.
- `variadic` on `[T]` or `Array<T>` makes `VARIADIC t[]`. Postgres builds the array: the caller pays one copy.
- `VARIADIC "any"` is a last parameter `[aorta.Any]`, without an annotation. Postgres's own `extract_variadic_args` lists the arguments or takes a `VARIADIC` array apart ([`any.blood`](../../runtime/aorta/any.blood)). An `Any` knows its type and whether it is NULL, `a.get<i32>()?` gives the value, and `a.text(cx)?` what SQL writes for it. An `Option<[aorta.Any]>` is `.None` if the array itself is NULL; without the `Option` that is an error.
- `[f64; 3]` as a parameter is an array of just so many elements, read in place. Another length is an error for the caller. The length has to be a number in the source, because glue is in another package. As a result it is not built: return a `Vec<T>`.
- SQL allows overloading, Blood does not. Two Blood functions may share one `name:`.

### 10.3 Set-returning functions: materialize

```blood
/// The words of a text, and where each stands.
@pg.fn(returns_table: "place, word", immutable, parallel_safe, rows: 100)
pub fn words(text: str, row: (i32, view str) -> () fails E) fails { E } { .. row(n, word)? .. }
```

**The last parameter takes a row.** The author calls it, and never sees a tuplestore. A closure needs no name for the type of a row, borrows its values only for the call, and lets a test pass a function of its own that collects them.

1. Before the first row the glue calls `InitMaterializedSRF`, which checks the call and makes the tuplestore.
2. Each call of `row` turns its values into words, and `tuplestore_putvalues` copies them. By-reference values are formed in a context that is reset after each row.
3. The tuplestore goes to disk at `work_mem`.
4. `row` can fail, when a user cancels the query or the disk is full. That is why the type has `fails E`. A `?` that is missing does not compile.

A set of one column takes `row: T -> () fails E`, and `returns_table` is optional. A row that is a `@pg.composite` is given as the struct.

### 10.4 Set-returning functions: one value per call

```blood
@pg.series
pub struct Fibonacci { now: Option<i64>, next: Option<i64> }
pub fn Fibonacci.start() -> Fibonacci { .. }
pub fn Fibonacci.next(mut f: Fibonacci) -> Option<i64> { .. }
```

`start` has the arguments of the SQL function and `next` the type of a row; `.None` ends the set. The state lies in `multi_call_memory_ctx`, and is dropped with it, so an early `LIMIT` needs no special case.

| | Rows (10.3) | Per call |
|---|---|---|
| `SELECT f() .. LIMIT 5` in the list of a SELECT | computes everything | computes 5 |
| `FROM f() LIMIT 5` | computes everything | also computes everything: Postgres collects a function's rows either way |
| State between rows | local variables | a struct that owns its data |
| Arguments | there for the whole run | gone after `start`: keep what you need |
| Cost of a row | one wrapper | one entry point |

`aorta.Cache` cannot be a parameter of a series: Postgres keeps the state of the set where the cache would be. That is a mistake at its line.

### 10.5 Triggers

```blood
@pg.trigger
pub fn stamp(t: pgapi.TriggerData, cx: aorta.Context) -> aorta.TriggerResult needs { pgapi.Backend, pgsys.Raw } fails { aorta.Error } { .. }
```

`t` is Postgres's own struct, lent for the call. `.Keep` returns the row as it is, `.Skip` leaves it out, and `.Replace(tuple)` returns another. A trigger without a result keeps the row. `@pg.event_trigger` takes a `pgsys.EventTriggerData` and returns nothing. A function that is not called as a trigger fails with `39P01`. That test is Postgres's own convention, and the pointer would be wrong without it.

There is no safe API for the rows yet: [`examples/stamps`](../../examples/stamps) works with `pgapi` and `pgsys`. An `aorta.Trigger` (05, section 10) belongs to the next version.

### 10.6 Casts and operators

Both are `@pg.fn` functions; 04 owns the annotations. Nothing special crosses the boundary. A binary-coercible cast has no function and is only accepted by the tool between types of the same storage class, size and alignment.

### 10.7 Calling SQL functions

| Call | Form | Cost |
|---|---|---|
| A C function in `pgsys` | `pgsys.fn.numeric_add(..)?` with `Raw` | one guard |
| A function of SQL, built-in ones too | `cx.function("public.f(int4)")?`, then `let r: Option<R> = f.call((a, b))?` | a look into the catalogs, then one guard |
| Anything | SPI (05) | parse and plan |

`call.blood` has it. `cx.function` resolves the name with `regprocedurein` and keeps the `FmgrInfo` in `cx`. It does so each time, as pgrx's `fn_call` does, so a function that was dropped and made anew is found without a cache to clear. `f.call`:

1. Compares the number and the types of the arguments and the type of the result with those of Blood: `42883` or `42804`.
2. For a `STRICT` function with a NULL argument returns NULL without calling, as the executor does.
3. Builds the `fcinfo` itself, because `FunctionCall1` and its kin raise an internal error on NULL.
4. Checks no privileges, as `FunctionCallInvoke` does not. The documentation says so.

A set, an aggregate, a window function and a procedure are refused. The collation is the database's, or that of `f.collated(oid)`. Arrays go in and out as `Array<T>`: the types agree if their elements do. `mut found: aorta.Cache<aorta.Functions>` with `found.function(cx, "..")` looks a name up once for a call site: the `FmgrInfo` is then in `fn_mcxt`, where the cache is. Types of the author's own do not go through it. Blood does not know their OID, which is another in each database and after each `CREATE EXTENSION`, so a call would have to find it by name, in the schema where the extension is now, and keep it no longer than it is true.

## 11. Aggregates

04 owns the annotation and generated SQL. This section owns state.

### 11.1 Kinds of state

| State | Lives | Bound per group | Copies per row |
|---|---|---|---|
| **flat**: `@repr(C)`, `Copy` | one block in the aggregate context | none | 0: read and written in place |
| **parked**: any Blood struct | value bytes in the aggregate context, what it owns on Blood's heap | one reset callback | 0: moved in and out, `size_of<T>` twice |
| **sql**: a `@pg.type` | a datum managed by the executor | none | by-value 0; by-reference 1 |
| **expanded** | an expanded object | one context | 0 |

`flat` needs the least machinery and is the default. `parked` is for `Map`, `Vec` and sketches. `sql` allows parallel plans with no serialization functions.

### 11.2 Parking a Blood value

02 section 6.4 owns `Held<T>`; it was designed here because aggregates forced it. The obvious home, a `std.hot` box, has 65,536 slots per process (VERIFIED, `std/hot.blood`), and a hash aggregate holds one state for every group. A query with 100,000 groups would fail. All parked state now uses `Held`.

Parking puts the value's own bytes in palloc memory instead, with `Held.park`, `take` and `put` of 02.

- The block holds `Option<T>`. `take` swaps its bytes with those of a local `.None`, so at every moment exactly one place owns the value.
- **A trap between `take` and `put`** leaves `.None`. The value leaks, a later call fails with `aorta.lost()`, and the drop callback finds nothing.
- A `MemoryContextCallback` drops it: one C function per library, which switches on the type's number.
- It needs the address of a value on Blood's side. The code takes it from a `Vec` of one element, inside a function that holds the `Vec` as a parameter (rule in 13.1).

RAN on five majors: 300,000 groups in a hash aggregate, each with a `Map` and two rows. The drop callback ran once for each. Another 200,000 states grew the backend by at most 2 MB, against about 152 MB with the callback left out.

What it does not solve: Blood's heap is invisible to Postgres. A hash aggregate decides when to spill from the size of its contexts, so parked states can exceed `work_mem` unnoticed. The SQL gets `SSPACE` from `@pg.aggregate(space: n)`, which the planner uses. A state that must respect `work_mem` should be `flat` or `expanded`.

`Held` relies on moving a value by copying its bytes, which `std.hot` itself does. ASSUMED to stay true: TYPES-P2 keeps it tested.

### 11.3 The functions

```blood
@pg.aggregate(parallel_safe)
@derive(bind.Pack) pub struct Words { seen: Map<str, i64> }
pub fn Words.start() -> Words { Words { seen: Map.new() } }
pub fn Words.step(mut s: Words, word: view str) { .. }
pub fn Words.combine(mut s: Words, other: Words) { .. }
pub fn Words.finish(s: Words) -> Option<str> { .. }
```

**The methods of the state are the aggregate.** The names say what they are for, so the annotation does not list them, and a method that is missing or has the wrong form is a mistake at the struct or at its parameter.

| Method | |
|---|---|
| `start() -> T` | The state before the first row. A `Copy` struct of plain fields can leave it out: all fields are then 0. |
| `step(mut s: T, ..)` | One row. The parameters after `s` are the arguments of the aggregate. They are lent; one that the state keeps is `move w: str`, or a `clone` of it. A NULL for one that is no `Option` skips the row. |
| `finish(s: T, ..) -> R` | The result. With no rows it gets the state of `start`. `mut s` or `move s` makes the final function `read_write`, so that Postgres does not call it twice for one state. |
| `combine(mut s: T, other: T)` | For parallel plans. |
| `inverse(mut s: T, ..)` | Takes a row out, for the frame of a window. It may return a `bool`: `false` says that it cannot, and Postgres starts the frame again. |

- **Volatility.** `immutable`, `stable` and `volatile` go on the functions of the aggregate. `CREATE AGGREGATE` has no such option: Postgres records every aggregate as immutable, and reads the word of a transition function nowhere. It is said for those who look, as `json_agg_transfn` is stable.
- **State.** A `Copy` struct is a flat block in the aggregate's context, changed in place. Any other is held (11.2), and dropped with its group by one function for each library.
- **Parallel.** The state goes from a worker to the leader as bytes: a flat one as it is, another with `bind.Pack`. The bytes start with a hash of the fields, because after an upgrade a worker can load a newer library than its leader (V7). A mismatch is an error.
- **Ordered sets.** Parameters of `finish` after `s` are the direct arguments, as in `percentile(0.5) WITHIN GROUP (ORDER BY x)`. `hypothetical` marks a hypothetical set. The rows are collected and sorted in Blood, so they stay in memory.
- `space: n` tells the planner the size of a state on Blood's heap.
- **No function asks whether an aggregate calls it.** They have `internal` arguments, so SQL cannot call them.

A `state: "sql"` and an expanded state (11.1) are not built.

## 12. Cost

### 12.1 What a call allocates and copies

RAN: 200,000 calls of each on Debian x86-64, Postgres 18, release, with the calls of `palloc` and of Blood's heap counted. The value was inline and only read. The numbers are per call, without what the query itself does.

| Argument | `palloc` | Blood's heap | Bytes copied |
|---|---|---|---|
| `i64` and other numbers, `std.Uuid`, enums | 0 | 0 | 0 |
| `str`, `view str`, `Option<str>`, `[u8]` | 0 | 0 | 0 |
| a type of the author's that is a struct of views | 0 | 0 | 0 |
| `Jsonb`, `Numeric`, `Array<T>` | 0 | 0 | 0 |
| `str` for the step of an aggregate | 0 | 0 | 0, and what the step keeps |
| `[f64]`, also in a type of the author's | 0, or 1 | 0 | 0, or at most 126 |
| `[str]`, `[Option<str>]` | 0 | 1 | none of the texts; the list has 24 bytes for each |
| a composite | 1, or 2 | 0 | none of the texts; its columns, a word for each |
| a type that is stored packed | 0 | 1 for each text over 23 bytes | all, by design (9.1) |

- **`[f64]`.** In a value of at most 126 bytes Postgres can leave out three bytes of the header. The numbers are then at addresses where no `f64` can be, and are copied. C functions copy every argument for the same reason (`PG_GETARG_ARRAYTYPE_P`).
- **`[str]`.** A Blood slice needs its elements side by side, so a list of addresses and lengths is made. `Array<Text>` with `each` makes none.
- **A composite.** `heap_deform_tuple` needs a place for the columns. The second is for a row with a short header.

| Result | `palloc` | Blood's heap |
|---|---|---|
| all of an argument | 0 | 0 |
| a part of one | 1, the result | 0 |
| a value from a builder | 1, the result | 0 |
| a new `str` | 1, the result | 1 if it has over 23 bytes |

For each row of a set, against C's `generate_series` (200,000 rows, `FROM f()`):

| Row | `palloc` | Blood's heap | Time, ms |
|---|---|---|---|
| `generate_series`, in C | 2, the row in Postgres's store | 0 | 26 |
| a number, given to `row` | 2, the same | 0 | 27 |
| a number and a `view str`, given to `row` | 3: the text needs a header before Postgres copies it to the store | 0 | 39 |
| a number from a `@pg.series` | 2, the same | 0 | 30 |

A value that is kept between calls (`Cache`, `Session`, the state of a series or of an aggregate) moves to the call and back without the heap.

### 12.2 Time

The same runs, in ns per call on short values. An empty call of the author's costs what one in C does, and a few ns more for the text.

| | ns |
|---|---|
| `octet_length(text)`, which is C in Postgres | 4 |
| `str`, `view str`, `[u8]` | 9 to 12 |
| `[str]` of two | 71 |
| a composite of three columns | 196 |
| all of an argument as the result | 11 |
| a part of it | 34 |
| a new short `str` | 45 |

The first `palloc` for a row costs about 20 ns in any language: Postgres then has to reset the context after the row. So a function in C that copies its argument first, as most do with a type of their own, has paid that already, and one of Aorta's pays it with its result. That is why `->` of `bloodstore` takes longer than hstore's on small maps, though a second `->` on the same row costs the same in both, and `?`, which makes nothing, is faster.

## 13. Implementation

### 13.1 Unsafe code

Everything that forms a view, aims a window or takes an address is in one file, `runtime/aorta/mint.blood`: `lend_str`, `lend_slice<T>`, `lend<T>`, `standing<T>`, `address_of<T>`. 02's `Held` will be in the same file. 00 requires one minting file; this is it.

Rules for that file, each learned from a failure:

1. **Never use an address after the last mention of its owner.** Blood drops a local at its last use. Take addresses only inside a function that receives the owner as a parameter and makes the foreign call itself.
2. The span slot is written and read with no call between.
3. `lend_slice<T>` requires `T: Copy`. It checks nothing else: its callers have a length and an alignment from Postgres.
4. No generic operation is on a service; generic functions call monomorphic operations.
5. Every function states its lender in `from`.
6. Mint from the anchor field, `t.at`, not from the handle (4.1).
7. A foreign call that moves or frees memory is followed by a write to the handle's field, or sits behind a service operation that takes the handle `mut` (4.5).
8. Give a C function bytes through a parameter of type `[u8]`. A `str` parameter handed straight to a foreign operation counts as kept, and the caller's view is refused (CHECKED).
9. In C, test `VARATT_IS_EXTERNAL` before `VARATT_IS_SHORT`: an external value answers yes to both.
10. **What others change is behind a `std.cell.Cell`.** That is every handle of `pgapi`, and `Context`. Everything else that is lent is only read while it is lent.

Rule 10 is about release builds. Blood tells LLVM what a function may do with the pointers it is given (`param_abi` in `compiler/codegen/abi.blood`, and CHECKED in the bitcode):

| Parameter | LLVM is told | So |
|---|---|---|
| `x: T`, `x: view T` of a struct | `noalias readonly` | nobody writes there during the call |
| `x: [T]`, `x: view str` | `noalias readonly` for the elements | the same |
| `mut x: T` | `noalias` | only this function writes there |
| any of these, if `T` has a `Cell`, an `Atomic` or a `Mutex` in it, not behind a pointer | neither | anyone may write there |

The attributes hold for the pointer itself, not for pointers that are read from the struct, and loads carry none that say memory does not change. The way through `aorta_slot` hides nothing: LLVM follows the address back to the parameter. Two things went wrong for handles that were `{ priv first: u8 }` (CHECKED, on the Mac and on Linux, with and without LTO): a write through `x.raw()` was dropped, and a field that was read, changed by C and read again had its old value. `runtime/tests/src/handles.blood` has both. A dev build shows neither, and an offset added to the address can hide them, so run those tests with `--release`.

`Cell` is Blood's own type for this, so nothing had to change in Blood. It costs nothing that can be measured: bloodstore's `->` takes 1245 instructions with it and without it.

A write that does not go through a handle goes to a `mut` parameter, in the function that has it (`lent`, `point_at`, `swapped`, `aim`).

### 13.2 What it calls

There is no C file of types. Blood does this over generated wrappers. The `types` probes run it that way, except slices, building arrays, and reading and forming tuples:

| Need | Calls | Class |
|---|---|---|
| Look at a varlena | `VARATT_IS_EXTERNAL`, `VARATT_IS_COMPRESSED`, `VARDATA_ANY`, `VARSIZE_ANY_EXHDR` | nothrow, macros or functions by major |
| Detoast, or take a slice | `pg_detoast_datum`, `pg_detoast_datum_packed`, `pg_detoast_datum_slice` | guarded |
| Make a value | `palloc`, then writes from Blood | guarded, one call |
| Read or make a row | `heap_deform_tuple`, `heap_form_tuple`, `tuplestore_putvalues` | guarded, whole row in one call |
| Arrays | field reads, `ArrayGetNItems`, `deconstruct_expanded_array`, `construct_md_array` | mixed |
| Swap the bytes of a parked state | `Ptr.read` and `MutPtr.write` | no call |

A macro whose signature C does not give needs one line in the rules (01, section 7.3). Two version differences belong in 01's generated include header: `varatt.h` exists only from 16, and 19 no longer includes `utils/tuplestore.h` indirectly.

### 13.3 Versions

| Difference | Where handled |
|---|---|
| `varatt.h` separate from 16; macros became inline functions in 19 (VERIFIED in headers) | macro rules (01) |
| soft error contexts from 16 | 02 |
| `InitMaterializedSRF` flags: `bits32`, `uint32` in 19 | generated; both are `u32` |
| `make_range` error context; `numeric_*_opt_error` to `*_safe` in 19; `date2timestamp_opt_overflow` to `*_safe` in 19 | `@pg.only` |
| `pushJsonbValue` signature in 19 | `@pg.only` |
| `Interval` infinities from 17 | `pgsys.MAJOR` in `datetime.blood` |
| `oid8` in 19 | `@pg.only(min: 19)` |

Author code sees none of these except `oid8`.

### 13.4 Failure modes

| Condition | Result |
|---|---|
| Detoast fails: missing chunk, corrupt data | the Postgres error through `?` |
| Out of memory in palloc | `53200` through `?` |
| Array type disagrees with `T` | `42804` before reading |
| Result over 1 GB | `54000` |
| Invalid UTF-8 or NUL in a result | `22021` |
| Trap in a body | 02's rule; the row's palloc memory is freed with its context |
| Corrupt flat or packed value | `XX001` |
| Raw code hands a wrong datum to `from_datum` | undefined. That is what `std.Unsafe` means. |

## 14. Probes

[The deleted probes](https://github.com/eeeebbbbrrrr/aorta/tree/99f253e3781ab74035c9e0742c20cf2f0ad619db/probes/types) produced this section. Each had a control: a copy that must be recognized as one, a drop callback left out, a read past the end, or an accepted weak form.

Done, on 15.19, 16.15, 17.11, 18.6 and 19rc1, dev and release, unless no server is needed:

| ID | Question | Result | Program |
|---|---|---|---|
| TYPES-P1 | Do `str`, `[f64]`, `view Point`, `Option`, handles, NULLs, sets and a parked aggregate work in a server, with the copies this document states? | RAN: yes, counted | `text`, `arrays`, `state` |
| TYPES-P2 | Can a Blood value be parked in palloc memory and dropped by a context callback, including after a trap? | RAN: yes. 300,000 live groups; 200,000 states left no memory behind | `state` |
| TYPES-P3 | Can an array be filled in place through a `mut [T]`? | RAN: yes, with failure and trap inside, for `float8`, `int4` and `point` | `build` |
| TYPES-P4 | Are `Copy` anchored handles still caught through generic holders? Do builders catch a wrong context and use after finish? | CHECKED: yes, through a tuple, `Option`, `Vec`, `Map`, an author's enum and `FlatRef`. The accepted weak forms are in 4.5 and 6.2 | `reject` |
| TYPES-P5 | Can a flat type name its element type, and can glue mint `FlatRef<H, T>`? | RAN: yes, with a trait parameter; an associated type is not possible | `flat` |
| TYPES-P6 | Can a pure `FromCell` serve generic `get<T>` over a service? Can `SqlType` be implemented for `[T]`? | RAN in a unit test: yes, both | `cells` |
| TYPES-P13 | What does Blood do with invalid UTF-8 in a borrowed `str`? | RAN: a wrong answer or a trap, no read past the end | `utf8` |
| TYPES-P14 | What do positional writes cost against `fill`? | RAN: about 1.5 to 5 times the loop time, not within 20 percent (6.3) | `build` |
| TYPES-P17 | Is a per-call set's state dropped on early `LIMIT`, a closed cursor and a rescan? | RAN: once per state in each | `state` |
| STORE-P1 | Can a flat type with a head, two arrays and bytes be read in place without `pgsys.Raw`? | RAN: yes, after adding `rest` to `FlatRef` | `flat` |

Open:

| ID | Question | Smallest program | Expected | Fallback |
|---|---|---|---|---|
| TYPES-P7 | Do P1 to P4 hold on Linux arm64? **Yes**, as on x86-64 (RAN, `runtime/tests`) | the same suite | same results | per-platform layout self-test; positional writes only |
| TYPES-P9 | Is a pure Blood `jsonb` reader equal to `JsonbIterator`? | walk 100,000 generated documents both ways, on 15 and 19 | same event streams | one generated call per node |
| TYPES-P10 | Is `bind.Pack` output the same in dev and release, across OSes and Blood versions? | golden files | identical bytes | our own codec for stored types |
| TYPES-P11 | Does `Expanded<f64>` pass a read-write array through Blood? Reading through `[f64]` and PL/pgSQL's side of it are settled (8.3, `arrays`). | PL/pgSQL loop with 10,000 appends, on 18 | at most one copy | flatten once per call, documented |
| TYPES-P12 | Do combine, serialize, moving and ordered-set forms work with parked state? | `Seen` with two workers; a moving frame; `percentile` | equal to serial and to built-ins | `flat` or `sql` state only for those |
| TYPES-P15 | Do conversions work in `LATIN1` and `SQL_ASCII` databases? | P1's text cases in each | table 5.3 | bytes only outside UTF-8 |
| TYPES-P16 | Can `Tuple` keep a pinned descriptor and release it at context reset, with no leak warning on an assert build? | a composite argument in 100,000 rows | no warning | copy the descriptor into `cx` once per call site |
| TYPES-P18 | Can `aorta` supply a deriver for its own trait, usable from an author's package? | `@derive(aorta.StableHash)` on a struct in another package | compiles; hash equals the hand-written one | the generator writes the impl |
| TYPES-P19 | Do enum maps and static plans survive drop and recreate of the type or function in one session? | call, `DROP EXTENSION`, `CREATE EXTENSION`, call again | **Right answers**, tried by hand on 18.7: enums, composites and arrays of them, with other types under the next numbers, after a rollback and in another schema. A prepared statement gives Postgres's own `cached plan must not change result type` | resolve by name on every call, or clear all caches on any `TYPEOID` message |

## 15. Test strategy

- **Round trip.** For every row of table 7.1: generated values go Postgres to Blood to Postgres and compare equal under SQL `=` and in `send` form. Each runs as inline, short, compressed, external and, for arrays, expanded. 06 supplies the property-test harness.
- **Copy counts are tests.** Test builds count detoasts, allocations and bytes copied. Each cell of table 7.1 has an assertion. A change that adds a copy fails.
- **Agreement with C.** For each fixed type, size, alignment and `typbyval` against `pg_type` on each major. `StableHash` against `hash_bytes`. Dates against `j2date` across the whole range.
- **Rejections.** Each negative program from TYPES-P4 and each row of 4.4's "no" column, with expected codes, in 00's rejection suite.
- **Cache lifetime.** TYPES-P19 for every cache keyed by an OID.
- **Alignment.** Composite columns shifted by a leading `bool`, so `uuid`, `timetz` and short varlenas land on odd addresses. Runs with the undefined-behavior sanitizer on the C side.
- **Corruption.** Random byte changes to flat, packed, `jsonb` and range values must give an error, never a crash.
- **Limits.** Values at 126, 127, 2,000 and 2,040 bytes, 1 GB minus one, empty arrays, zero-dimension arrays, 6 dimensions, lower bounds other than 1.
- **Aggregates.** Every aggregate runs plain, grouped by hash and by sort, windowed, moving, with parallel workers and with no rows; all must agree.

## 16. Work items

| ID | Work | Depends on | Accepted when |
|---|---|---|---|
| TYPES-W1 | Move the probes to `probes/types/` with negative controls | AR-1 | **done**, and deleted since (14) |
| TYPES-W2 | `mint.blood` for views and addresses | RUNTIME-W5, BINDINGS-W6 | **done**: 36 lines. The compiler enforces rules 3 to 6; a test or a review has to find a breach of 1 and 2 |
| TYPES-W3 | By-value types, NULL; then the types of a fixed size | TYPES-W2, CODEGEN-W4 | **done** in the runtime (3.5): the extreme values of each go through unchanged. `timetz`, `macaddr` and `tid` are in 7.10 |
| TYPES-W4 | `Text`, `Bytea`, encodings, slices | TYPES-W2, RUNTIME-W5 | **done**: every storage form, three encodings, slices |
| TYPES-W5 | Builders that write in place | TYPES-W4 | **done**: `TextBuilder`, `ByteaBuilder`, `NewArray` (6.2). Speed of `fill` is that of TYPES-P14 and was not measured again |
| TYPES-W6 | The rest of `Array` (8.2), arrays of any type, expanded arrays | TYPES-W4 | `Array` and `aorta.Any.elements` **done**. `Expanded<T>` is for the next version: on 15 to 17 PL/pgSQL copies the array on every call whatever we do, and on 18 the plain form is linear already (8.3) |
| TYPES-W7 | `Tuple`, `TupleBuilder`, `@pg.composite` support | TYPES-W4, CODEGEN-W5 | `@pg.composite` **done** (7.6): added and dropped columns are tested. `Tuple` opens, changes and makes a row of any type. **Next version:** access to its fields by type, because it is what rows of a query need, and safe SPI comes then |
| TYPES-W8 | Dates and times | TYPES-W3 | the types and their conversions **done** (7.2), and dates agree with Postgres from year 1 to 9999. **Next version:** arithmetic with time zones. Postgres's own functions for it are in `pgapi`, and an API of ours would only repeat them |
| TYPES-W9 | `Numeric`: conversions, arithmetic | TYPES-W4 | **done** (7.4): equal to Postgres's own output, casts and order for signs, fractions, extremes, NaN, and values of 80,000 digits |
| TYPES-W10 | `Json`, `Jsonb` reader and writer | TYPES-W4 | the reader **done**, in place (7.5): equal to what Postgres prints for documents of 1 to 400 keys; the writer **done**, through `pushJsonbValue`: the bytes are those that Postgres makes |
| TYPES-W11 | Ranges, multiranges, network, geometric, bit types | TYPES-W3, TYPES-W4 | the six built-in ranges **done** (7.7): taken apart and made again, they are the same. Structs of the headers and `inet` **done** (7.10). Not built: `bit`, `varbit`, `path`, `polygon`, multiranges. They stay a `pgsys.Datum` |
| TYPES-W12 | Enums, domains, `Any` | TYPES-W3 | enums and domains **done** (7.8). `anyelement` is a `pgsys.Datum` or an `aorta.Any` (7.9) |
| TYPES-W13 | Custom types: fixed, laid out, packed, I/O, hashing | TYPES-W5, CODEGEN-W5 | fixed, packed and read in place, text and binary I/O, `HashKey`, subscripts, statistics, results made in place (9) and modifiers (9.3) **done** |
| TYPES-W14 | Rows, `@pg.series` | TYPES-W4, RUNTIME-W7, CODEGEN-W5 | **done** (10.3, 10.4) |
| TYPES-W15 | Aggregates: flat and held state, combine, moving, ordered-set | TYPES-W3, RUNTIME-W7, RUNTIME-W9, CODEGEN-W5 | **done** (11.3): parallel and moving results equal those of a plain query, and ordered and hypothetical sets those of `percentile_disc` and `rank` |
| TYPES-W16 | Calling a SQL function by name | TYPES-W3 | **done** (10.7): NULL, `STRICT` and collation match the executor on 15 to 19 |
| TYPES-W18 | Benchmarks for section 12 on a quiet machine, with C equivalents | TYPES-W4, TYPES-W14, TYPES-W15 | **done** once: times in 12.2, allocations and copied bytes of every type in 12.1, bloodstore against hstore in its README. A run for each release comes with RUNTIME-W14 |

Order: W1, W2, W3, W4 first. They unblock 04's glue and 05's SPI.

## 17. Needed from other specs

| From | What |
|---|---|
| 01 | `NullableDatum`; a generated include header that covers `varatt.h` and `tuplestore.h` per major; `typlen`, `typalign` and OIDs of built-in types as constants; the nothrow class for the varlena macros |
| 02 | `Held<T>`, `Cache`, `Session`; the callback entry point; expression types of a call, which `aorta.Any` reads |
| 04 | The extended `Pass` set; `@pg.series`, `@pg.type(flat \| packed)`, `trust_domain`, `space:`, `@pg.other`; generated impls of `Labels`, `FromRow` and `IntoRow`; the `<ext>_drop_state` export |
| 05 | Syscache invalidation for enums and functions; SPI rows and slots use `FromCell` |
| 06 | Copy counters in test builds; databases in three encodings; value generators for every type in 7.1 |

## 18. Rejected alternatives

| Alternative | Why not |
|---|---|
| Convert everything to owned Blood values | Fails R6. |
| One `Datum` type with `get<T>()` as the main interface | Moves type errors to run time. Kept as `Any`, where SQL itself is dynamic. |
| `PG_GETARG_*` in C with typed bodies | 04 rejected it: C would need the resolved types. |
| A cache that detoasts each argument once per call, invisibly | Hides the cost and keeps the copy alive. `flat()` says it in the code. |
| Always detoast on entry | Wastes work for functions that only test NULL, return the argument or read a header. |
| `std.time.Timestamp` for `timestamptz` | Cannot hold valid values (7.2). |
| CBOR for packed types, as pgrx | `pkg/cbor` exists and would work. Field names in every value cost space, and the self-description is not used. An author can still choose it by writing `FromCell`. |
| Value-per-call as the default for sets | Slower per row, state cannot borrow, and no gain in `FROM`. |
| Growing a `Vec` into palloc memory through its header | A `push` past capacity would call Blood's `realloc` on a palloc pointer. The window is only ever lent as a slice. |
