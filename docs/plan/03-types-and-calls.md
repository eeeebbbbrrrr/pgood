# 03. Types and calls

How values cross between Postgres and Blood, what each crossing copies, and how functions, set-returning functions, aggregates and triggers receive and return them. Owns R6; serves R3, R4, R5, R8 and R10. Builds on [00-architecture.md](00-architecture.md). Section 17 records the interface points that were in dispute and how each was settled.

**Evidence.** Blood 0.0.19, source at commit `ffbc467`; pgrx 0.20.1; Postgres 15.19, 16.15, 17.11, 18.6 and 19rc1. Paths are relative to those repositories. **RAN**: compiled and executed on macOS arm64. **CHECKED**: accepted or rejected by `blood check`, not executed. **VERIFIED**: read at the cited symbol. **ASSUMED**: has a probe in section 14. The programs are in [`probes/types/`](../../probes/types/), and `probes/run types` runs them. Linux is untested throughout. Statements about Postgres internals without a mark come from its headers and documented behavior.

No PGOOD library exists. "RAN" refers to probes with the shapes described here, over generated bindings and entry points.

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
| `s.split(" ")` and `std.text.split_views(s, " ")` are refused with `view_escapes` when `s` is a `view str`, and accepted when `s` is a `str` parameter (CHECKED). It happens with no PGOOD type involved. | Section 5.2 |
| `-> view str from { t }` on a function that borrows `t` ties the result to the caller's local `t`, not to what `t` borrows from. A view read through a local handle could then not be returned. With `move t` it can, and wrong uses are still refused (CHECKED, both). | Section 4.1 |
| `mut` on a parameter ends earlier views only if the body writes the parameter or passes it `mut` to a service operation. Blood reads the body, not the signature (CHECKED, both). | Section 4.5 |
| `std.bytes.of_str(s)` copies the text. Passing `s` where `[u8]` is expected does not (RAN). | Section 5.2 |
| A trait can take a type parameter, `Flat<T>`, but cannot have an associated type (`syntax_error`). | Section 9.2 |
| Services cannot have generic operations (`not_built_yet`). | Section 4.4 |

## 3. Conversion model

### 3.1 The body

The entry point belongs to 02 (section 2.1) and the glue body to 04 (section 5). Arguments and results go by value, a type held by reference as its `Datum`. Everything below happens inside the glue body, in generated Blood.

### 3.2 `Pass`: how a type crosses

04 resolves each parameter and result to a `SqlShape` before it writes glue. Its `pass` field takes these values. Each has one argument helper and one result helper in `pgood`.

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

This extends 04's three values; the table is data that the tool reads, so 04's generator does not change. `Pod` and `Fixed` differ because of alignment and size, explained in 7.3.

`Option<T>` wraps any of them and maps to NULL. `SqlType` can be implemented for `[T]` and for `str`, and `SqlType.sql<view str>()` resolves to the `str` impl (RAN). So 04 can resolve these spellings through the trait and needs no special cases for them.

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

| pgrx | PGOOD | Difference |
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

The checker is field-sensitive: reading a plain field of a handle after its context is deleted is accepted; using the whole handle is not (CHECKED). `priv` fields can only be read inside `pgood`, but handle code must never offer an accessor that depends on contents without borrowing the handle.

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
| `Sorted<T>` | the next `each` step reuses the buffer | the value is lent to the closure only |
| `Rows<T>` | the row context is reset by each `push` | lends nothing |
| `Held<T>` | `take` moves the value out | glue only; lends nothing |
| Detoasted copies | nothing: one is never freed or reused before its context ends | with the context |
| `Text`, `Array<T>`, `Tuple`, `Jsonb`, `Range<T>`, `FlatRef` | nothing: read-only. `Tuple.with` makes a new tuple. | with the context |

05's batches, slots and connections follow the same rules.

## 5. Reading varlena values

### 5.1 The four forms

| Form on arrival | Test | `str`, `[u8]` | `[T]`, flat types |
|---|---|---|---|
| 4-byte header, inline | nothrow | 0 copies | 0 copies |
| 1-byte header | nothrow | 0 copies; contents may be unaligned | 1 copy, at most 126 bytes, to align |
| compressed, inline | guarded detoast | 1 (decompression) | 1 |
| external | guarded detoast | 1, or 2 if also compressed; plus buffer reads | same |
| expanded object | guarded flatten, or read in place | as section 8.3 | as section 8.3 |

The varlena macros for the first two are nothrow wrappers: no guard, no palloc (RAN). `pgood` lends the bytes through the slot of 00 section 4.4. Detoasting is a guarded call and allocates in the argument's context.

Small arrays read from a table usually arrive with a 1-byte header, because `array` types have `extended` storage. A two-element `float8[]` from a tuple therefore costs a small copy in PGOOD, as it does in C.

### 5.2 `str` or `Text`

```blood
@pg.fn(name: "slen", immutable)
pub fn slen(s: str) -> i64 { s.len().to_i64() }                 // reads all of it, no effects

@pg.fn(name: "newer", immutable)
pub fn newer(cx: pgood.Context, a: pgood.Text, b: pgood.Text, pick_b: bool) -> pgood.Text from { cx, a, b } {
    if pick_b { b } else { a }                                  // returns one, reads neither
}
```

Use `str` unless you have a reason not to. It is the fastest form (section 12), a function that takes it is pure and can be tested without a server, and it avoids a Blood limitation: iterating `split` or `split_views` over a `view str` obtained inside the same body is refused. Passing the view to a function with a `str` parameter works and copies nothing. Inside it, `split` still copies each part into an owned `str`; `split_views` copies none.

Methods on `Text`; `Bytea` has the same with `as_bytes`:

| Method | Cost |
|---|---|
| `t.as_str()? -> view str from { t }` | as 5.1. **Each call detoasts again** if the value is toasted. |
| `t.flat(cx)? -> Text from { cx, t }` | detoasts once and returns a handle to the result; returns `t` itself if already inline |
| `t.raw_len()? -> u64` | reads the header or TOAST pointer only (`toast_raw_datum_size`) |
| `t.stored_len()? -> u64` | header only (`toast_datum_size`) |
| `t.slice(cx, off, len)? -> Bytea from { cx }` | 1 copy of the slice. For external uncompressed values it fetches only the chunks needed. |
| `t.prefix_str(cx, n)? -> Text from { cx }` | as `slice`, trimmed to a character boundary with `pg_mbcliplen` |
| `t.to_owned()? -> str` | 5.1 plus 1 |
| `t.datum() -> u64` | none; for raw calls |

Three traps for authors, documented with examples:

- A loop that calls `as_str()` on a toasted value detoasts each time. `pgood check` warns when `as_str` is called on a parameter inside a loop.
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
| the argument handle | 0 |
| a handle to something in `cx` | 0 |
| a finished builder | 0 |
| `str`, `Vec<u8>`, `Vec<T>` | 1: one `memcpy` into palloc memory |
| a by-value type | 0 |
| a `Pod` struct | 1, of its size |

Blood's heap and `palloc` are different allocators, so 02's rule stands: a `Vec` can never become a datum.

### 6.2 Builders

```blood
pub fn initials(cx: pgood.Context, t: pgood.Text) -> pgood.Text from { cx } needs { pgood.Mem } fails { pgood.Error } {
    let b = cx.text_builder(16)?
    add_words(mut b, t.as_str()?)?
    b.finish()?
}
fn add_words(mut b: pgood.TextBuilder, s: str) needs { pgood.Mem } fails { pgood.Error } {
    for w in s.split(" ") { if w.len() > 0 { b.push(w)? } }
}
```

CHECKED against stubs, with free operations in place of methods. The split into two functions is needed because of the `view str` limitation in 5.2.

```blood
pub struct TextBuilder { priv h: u64, priv at: view Context }      // not Copy
fn finish(move b: TextBuilder) -> Text from { b }
```

The two details that matter:

- **The builder keeps the anchor.** A version whose `finish(cx, b)` took the context a second time let a value built in a child context be returned as the parent's. The checker accepted it. With the anchor in the builder the same program is `view_escapes` (CHECKED, both).
- **`finish` moves the builder**, so writing afterwards is `use_after_move` (CHECKED).

The memory is one palloc chunk with a 4-byte header, grown with `repalloc`, so growth may move data: amortized at most about one extra copy, and none if the capacity was right. `finish` writes the length. The limit is 1 GB minus the header, error `54000`.

| Builder | Makes | Extra |
|---|---|---|
| `TextBuilder` | `text`, `varchar`, `json`, `xml` | `push(str)`, `push_char`, `push_i64`, `push_f64` |
| `ByteaBuilder` | `bytea` | `push_u8`, `push_u32_be`, ..., `set_at(off, bytes)` for back-patching |
| `FlatBuilder<H, T>` | flat custom types, section 9.2 | `head(h)`, `push(t)` |
| `cx.new_array<T>(n)` | `NewArray<T>`: array of a fixed type, no nulls | `out.set(i, v)`, below; `finish()` gives the `Array<T>` |
| `ArrayBuilder<T>` | any array, nulls and dimensions | `push(Option<T>)`; `accumArrayResult`, batched |
| `TupleBuilder` | composites | section 7.6 |

`str` passed to a builder is copied straight into the result, so `b.push("$name: $n")` costs one temporary. `push_i64` avoids it.

### 6.3 Writing through a slice

Blood will not let a slice made from a raw pointer be written: no loan tracks the memory. Two ways exist.

**Positional writes.** `out.set(i, v)` calls `MutPtr.write_at` after a bounds check. No undocumented behavior. This is the **default** and backs every builder. It makes no copy, but it is not faster than making one: see below.

**A borrowed `Vec` header.** An empty `Vec<T>` is `{ ptr, len, cap }`, as Blood's language guide documents. The library aims those three words at the palloc block, lends `view_of_mut()` to the author's closure and resets the words to zero in a `defer` before the `Vec` is dropped.

```blood
pub fn vadd(cx: pgood.Context, a: [f64], b: [f64]) -> pgood.Array<f64> from { cx } needs { pgood.Mem } fails { pgood.Error } {
    if a.len() != b.len() { fail pgood.Error.new(pgood.ARRAY_SUBSCRIPT, "length mismatch") }
    let r = cx.new_array<f64>(a.len())?
    r.fill() { out => for i in 0..a.len() { out[i] = a[i] + b[i] } }?
    r.finish()
}
```

This is the shape that RAN on five majors, except that the probe's functions were specific to `f64`. `fill` for `i32` and a 16-byte struct ran too, from code that holds `std.Unsafe`: a service has no generic operations, so safe author code gets named element types only (4.4). The author gets an ordinary `mut [T]`, which vectorizes and works with any function that takes one. The closure sees only a slice, so it cannot `push` past the end. It depends on a layout the guide describes but does not promise. `MutPtr.view_mut(len)` in Blood (U6 in 00) would replace the trick.

**Measured (TYPES-P14).** Adding two `float8[]`, nanoseconds per element beyond allocating the result, one laptop, 18.6 with assertions:

| Elements | Positional | Lent slice | `Vec`, then one copy | C |
|---|---|---|---|---|
| 100 | 0.55 | 0.30 | 0.57 | 0.04 |
| 1,000 | 0.48 | 0.16 | 0.43 | 0.14 |
| 10,000 | 0.27 | 0.05 | 0.45 | 0.06 |
| 1,000,000 | 0.35 | 0.04 | 0.33 | 0.14 |

The probe expected positional writes to be within 20 percent of the slice. **They are not: over repeated runs the loop took about 1.5 times as long for 100 elements and 2 to 5 times for more, which is about as long as building a `Vec` and copying it.** Values under 0.1 are below what this measurement resolves. The server with assertions hides this, because it spends more than 6 ns per element on allocation. So positional writes save memory and not time.

**`fill` is in 1.0.** On release servers (Linux x86-64, 15 to 19, 1,000 elements) positional writes took 0.74 ns per element, the lent slice 0.21 and C 0.21. Calls into PGOOD should cost what C costs, and only the slice does. `set` stays for sparse writes.

What is known about `fill`:

- A self-test in every build checks the layout. If it fails, `fill` becomes a temporary `Vec` plus one copy. Author code does not change.
- A trap inside skips the `defer`. The window then leaks with a foreign pointer in it. Nothing frees it, so this leaks a few dozen bytes and is not a double free (RAN: the backend survived).
- `new_array` must zero the memory first, for this and for positional writes, so a partly filled array never shows old contents. (The probe did not.)

With `MutPtr.view_mut(len)` in Blood (U6), `fill` needs no trick.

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
| `T[]` | `Expanded<T>` | Handle | 0 if already expanded, else 1 | 0 | 8.3 |
| range over fixed `T` | `Range<T>` | Handle | **V** 0*; bounds decoded | 1 | 7.7 |
| multirange | `Multirange<T>` | Handle | **V** 0*; decoded one range at a time | 1 | |
| composite, `record` | `Tuple` | Handle | **V** 0*; varlena columns 0 | builder 1 | 7.6 |
| composite | `@pg.composite` struct | Row | by-value columns 0, `str` 1, `Text` 0 | 1 | |
| `point`, `lseg`, `box`, `line`, `circle` | `Point`, `Lseg`, ... or a view | Pod | 0 | 1 | arrays of `f64`; a `view Point` RAN |
| `path`, `polygon` | `Path`, `Polygon` | Handle | **V** 0* | 1 | header plus `[Point]` |
| `inet`, `cidr` | `Inet`, `Cidr` | Handle, Decode | **V** 0; 20 bytes decoded | 1 | converts to `std.sys.IpAddr` and a prefix length |
| `macaddr`, `macaddr8` | `MacAddr`, `MacAddr8` | Fixed | 1 | 1 | 6 and 8 bytes |
| `tid` | `Tid` | Fixed | 1 | 1 | 6 bytes, 2-byte alignment; 05 owns the type |
| `int2vector`, `oidvector` | `[i16]`, `[Oid]` | Slice | 0* | 1 | |
| enum | `@pg.enum` enum | Label | 0, plus a cached lookup | 0, plus a cached lookup | 7.8 |
| enum not ours | `EnumOid`, `str` | Bits, Decode | 0 / 1 | 0 | label through syscache |
| domain | refined type | as the base type | base | base | 7.8 |
| `anyelement` and family | `Any` | Handle | 0 | 0 | 7.9 |
| `anyarray` and family | `AnyArray` | Handle | **V** 0* | 0 | |
| `anyrange`, `anymultirange` | `AnyRange`, `AnyMultirange` | Handle | **V** 0* | 0 | |
| `"any"`, `VARIADIC "any"` | `[Any]` | Handle | 0 | n/a | |
| `internal` | `Internal` | Bits | 0 | 0 | 7.9 |
| `void` | `()` | none | n/a | 0 | |
| `trigger`, `event_trigger` | 05's types | n/a | 0 | 0 | |
| extension base type | author struct | Pod, Handle, Decode | 9 | 9 | |
| other extension's type | `Opaque`, or a hand-written `SqlType` | Handle | 0 | 0 | |

Not planned as safe types: `pg_node_tree`, `pg_ndistinct` and other statistics types, `txid_snapshot`, `refcursor` as anything but `str`. All are reachable raw.

### 7.2 Dates and times

```blood
@derive(Copy, Eq, Ord, Hash) @repr(C) pub struct Timestamp   { priv us: i64 }    // from 2000-01-01, no zone
@derive(Copy, Eq, Ord, Hash) @repr(C) pub struct TimestampTz { priv us: i64 }    // UTC
@derive(Copy, Eq, Ord, Hash) @repr(C) pub struct Date        { priv days: i32 }
@derive(Copy, Eq, Ord, Hash) @repr(C) pub struct Time        { priv us: i64 }
@derive(Copy) @repr(C) pub struct Interval { pub us: i64, pub days: i32, pub months: i32 }
```

`std.time.Timestamp` is an `i64` of **nanoseconds** (VERIFIED, `std.sig`), which covers about 1677 to 2262. Postgres covers 4713 BC to 294276 AD in microseconds, and has infinities. Mapping to it directly would fail on valid data, so conversions are explicit:

- `t.to_std() -> std.time.Timestamp fails { Error }`: `22008` outside the range or for an infinity.
- `Timestamp.from_std(x)`: truncates to microseconds, toward negative infinity.
- `t.is_finite()`, `Timestamp.INFINITY`, `NEG_INFINITY`. For `Interval`, infinities exist from 17; `is_finite` is `true` before that.
- `Date.to_std()`, `to_ymd()` and arithmetic are pure Blood, tested against `date2j` and `j2date`.
- Anything needing a time zone (`date_trunc`, local fields, formatting) calls Postgres through a guarded wrapper. Blood's own zone data must never be used: results would differ from SQL.
- `Interval` has no `Ord`. Postgres compares it by normalizing months to 30 days; `sql_cmp` does the same, and `==` is not offered, because `1 month` equals `30 days` in SQL.

`pgood.now()` is the transaction start, as SQL's `now()`; `clock_timestamp()` is separate.

### 7.3 `Pod` and `Fixed`

A by-reference type can be viewed in place only if the Blood struct has the same size **and** the datum is always aligned for it. Two built-ins fail quietly if treated as `Pod`:

- **`timetz`** is 12 bytes with 8-byte alignment. A Blood `@repr(C)` struct of `i64, i32` is 16 bytes, so a view would read 4 bytes past the end.
- **`uuid`** has `char` alignment, so in a tuple it may start at any address. It is also stored big-endian, while `std.Uuid` is two native `u64`.

`Fixed` types copy their bytes out through a nothrow wrapper and decode them in pure code: `trait FixedBytes { fn size() -> u64; fn from_bytes(b: [u8]) -> Self; fn put(x: Self, mut out: [u8]); }`. For 16 bytes the copy costs less than a branch.

The generator accepts a type as `Pod` only when its `typlen`, `typalign` and the compiler's size and alignment agree. For built-ins a test compares them with `pg_type` on every major.

### 7.4 `numeric`

The layout is private to `numeric.c`, so we do not read it.

- `Numeric` is a handle. `n.add(cx, m)?`, `cmp`, `round`, `is_nan`, `is_inf` are guarded calls to the same functions SQL uses. Results live in `cx`.
- `Numeric.from_i64(cx, v)?` uses `int64_to_numeric`.
- `n.to_i64()?` uses the version's no-throw form: `numeric_int4_opt_error` exists on 15 to 18, `numeric_int8_opt_error` on 17 and 18, and 19 renames both to `*_safe` with an error context (VERIFIED in headers). On 15 and 16 `to_i64` goes through a guarded `numeric_int8`.
- `n.to_decimal()?` decodes `numeric_send` output, a public and stable format, into `pkg/decimal`'s 16-byte `Decimal`. Error `22003` when it does not fit. That type holds far fewer digits than `numeric`, so the conversion is never implicit: the author asks for it by writing `Decimal`.
- Sums over many rows should use a `Decimal` or `i128` state rather than one guarded call per row.

### 7.5 `json` and `jsonb`

**`json`** is text. `std.json.Cursor.new(bytes)` walks a `[u8]` without allocating (VERIFIED, `std.sig`), so reading one field of a large document needs no tree and no copy.

**`jsonb`** is a binary tree that `pg_upgrade` carries between majors unchanged, and `utils/jsonb.h` describes it. `Jsonb` reads it in pure Blood over the detoasted bytes:

```blood
pub fn Jsonb.root(move j: Jsonb) -> JsonbView from { j } needs { Mem } fails { Error }
pub fn JsonbView.get(move v: JsonbView, key: str) -> Option<JsonbView> from { v }     // binary search, by length then bytes
pub fn JsonbView.at(move v: JsonbView, i: u64) -> Option<JsonbView> from { v }
pub fn JsonbView.as_str(move v: JsonbView) -> Option<view str> from { v }             // 0 copies
pub fn JsonbView.numeric(v: JsonbView, cx: Context) -> Option<Numeric> from { cx } ..
```

Every offset is checked against the length of the value, so corrupt data gives an error and not a wild read. The alternative, one C call per node through `JsonbIterator`, costs a wrapper per step and is kept as the fallback (TYPES-P9).

**Writing `jsonb`** replays a batch of events in C: Blood fills a buffer of begin, key, value and end records, and one guarded wrapper calls `pushJsonbValue` for each. Postgres then sorts and de-duplicates keys, which we must not reimplement. 19 changed the function to take a `JsonbInState` (VERIFIED), and that stays inside the wrapper. Two copies.

### 7.6 Composites and tuples

`Tuple` wraps a composite datum and its descriptor. Both are anchored: `priv t`, `priv desc`, `priv at`. The descriptor comes from the type cache with a reference held until the context is reset; the library registers the release.

```blood
pub fn Tuple.get<T: FromCell>(t: Tuple, col: str) -> Option<T> needs { Mem } fails { Error }
pub fn Tuple.text(move t: Tuple, col: str) -> Option<Text> from { t } needs { Mem } fails { Error }
pub fn Tuple.columns<T: FromRow>(t: Tuple, names: [str]) -> T ..            // one deform for all
pub fn Tuple.with<T: IntoDatum>(t: Tuple, cx: Context, col: str, v: T) -> Tuple from { cx } ..
```

- **The type is checked.** `get` compares the column's type OID with `T`'s, looking through domains, and raises `42804` naming both. pgrx does this too.
- `with` calls `heap_modify_tuple`, one copy of the row. `cx.tuple(type)? { b => b.set("a", 1)? }` builds from nothing.
- Dropped columns are skipped; asking for one is "column does not exist".
- A composite datum may contain external TOAST pointers only if it broke the rules; on return, glue calls `HeapTupleHeaderGetDatum`, which flattens them. That is why "out" is at least one copy when a column is toasted.
- An expanded record (from PL/pgSQL) is flattened on first use: one copy. Reading it in place is P2.

`@pg.composite` generates `FromRow` and `IntoRow`. Its fields are matched to columns **by name** and checked once per call site, so `ALTER TYPE ... ADD ATTRIBUTE` does not shift them.

### 7.7 Ranges

```blood
@derive(Copy) pub enum RangeBound<T> { Unbounded, Inclusive { v: T }, Exclusive { v: T } }
@derive(Copy) pub enum RangeOf<T> { Empty, Span { lower: RangeBound<T>, upper: RangeBound<T> } }

pub fn Range.parts<T>(r: Range<T>) -> RangeOf<T> ..                               // range_deserialize, guarded
pub fn Range.make<T>(cx: Context, r: RangeOf<T>) -> Range<T> from { cx } ..
```

`parts` returns bounds as stored. `make` calls `make_range`, which applies the type's canonical function, so `[1,3]` over `int4` comes back as `[1,4)`. A function that returns a range should expect that. Bounds over `text` or `numeric` are handles into the range's memory. `make_range` gained an error-context argument in 16 (VERIFIED in headers); the shim hides it.

Operators (`contains`, `overlaps`) call Postgres and compare with the range's own collation and operator class. They are not written in Blood.

### 7.8 Enums and domains

**Enums.** SQL enum values are OIDs that differ per database. For `@pg.enum` the library keeps a map between OID and variant index per call site, filled through `ENUMOID` and `ENUMTYPOIDNAME` and invalidated with the syscache. The map is tied to the resolved type OID, and the OID to a `TYPEOID` invalidation: after `DROP EXTENSION` and `CREATE EXTENSION` in one session the type has a new OID, and the next call resolves the name again. `Labels` is the generated pure trait: `fn labels() -> [str]`, `fn from_index(i: u32) -> Self`, `fn index(x: Self) -> u32`.

- A label in the database with no variant (someone ran `ALTER TYPE ... ADD VALUE`) is an error `22P02` naming the label. An `@pg.other` variant can receive it.
- A value added in the current transaction cannot be used until commit; Postgres raises that itself.

**Domains.** The value has the base type's form. Arguments were checked by Postgres. Glue also runs Blood's `T.check` before constructing the refined type, because an unchecked value would trap. **Results are not checked by Postgres**: a C function that returns a domain is trusted. Glue therefore calls `domain_check` on domain results, one guarded call. `@pg.fn(trust_domain)` skips it.

### 7.9 Polymorphic and `internal`

```blood
@derive(Copy) pub struct Any { priv d: u64, priv typ: Oid, priv len: i16, priv byval: bool, priv align: u8, priv at: view Context }

pub fn first_not_null(cx: pgood.Context, a: Option<pgood.Any>, b: Option<pgood.Any>) -> Option<pgood.Any> from { cx, a, b }
```

- The type comes from `get_fn_expr_argtype` once per call site, cached. If it is unknown (a direct call from C), error `42804`.
- `a.get<T: FromCell>()?` checks the OID before decoding. pgrx had to make its unchecked version `unsafe` in 0.20; ours has no unchecked safe form.
- `a.cmp(b)?`, `eq`, `hash` use the default operator class through the type cache, with the call's collation. `a.show()?` uses the output function.
- **A result must have the resolved type.** Glue compares the returned `Any` with `get_fn_expr_rettype` and raises `42804` on a mismatch. Without that check a safe function could hand Postgres a text pointer labelled `int4`.
- `internal` arguments and results are allowed only where Postgres requires them: aggregate support, planner support, index support, `_recv`. The library gives those typed wrappers. `Internal` itself is an opaque word with `needs { std.Unsafe }` to use. SQL functions cannot take it otherwise, as Postgres refuses to let users call them.

Blood generics do not map to SQL polymorphism. A generic Blood function needs one `@pg.fn` per SQL type; `Any` covers code that truly works on all of them.

## 8. Arrays

### 8.1 `[T]`

Given when the array has no nulls and `T` is `Bits` or `Pod`. Multidimensional arrays arrive flattened in storage order; take `Array<T>` to see dimensions. A `[bool]` is one byte per element, as in Postgres. The null bitmap is only consulted if present, so an array with a bitmap and no actual nulls passes.

For `T` by reference and variable in length, such as `text[]`, `[str]` is impossible without a copy, since elements are packed with headers. `[pgood.Text]` is offered instead: the elements stay in place and the slice of handles is an allocation of 16 bytes each.

### 8.2 `Array<T>`

```blood
a.len()   a.dims() -> [i32] from { a }   a.lower_bounds()   a.has_nulls()
a.get(i)? -> Option<T>                               // T: FromCell, owned
a.texts(cx)? -> [Option<Text>] from { cx, a }        // one pass, elements in place
a.f64s()? -> [f64] from { a }                        // and the other built-in fixed types
a.each() { x => ... }?                               // Option<T>, sequential
```

`get(i)` on fixed-length elements without nulls is an index. Otherwise finding element `i` means walking from the start, and a loop over `get` would be quadratic. A `Copy` handle cannot fill in a cache of its own later, so `a.indexed(cx)? -> Array<T>` makes one pass and returns a handle that has the offsets, 4 bytes per element in `cx`. `each` needs none.

### 8.3 Expanded arrays

PL/pgSQL keeps array variables expanded. Passing one to a function that detoasts flattens it, one full copy per call, so a loop calling `f(arr, i)` is quadratic. That is an old performance bug in many extensions.

```blood
pub fn append(cx: pgood.Context, move xs: pgood.Expanded<f64>, x: f64) -> pgood.Expanded<f64> from { cx } ..
```

- `[T]` and `Array<T>` parameters detect an expanded datum and read `dvalues` when it is present and the elements are by value with 8 bytes, or `fvalue` when the flat form is cached. Otherwise they flatten. For `[f64]`: 0 copies, also after PL/pgSQL has assigned an element (RAN, 1,000 calls). **For `[i32]` and other narrow types, every call after such an assignment flattens the array** (RAN: 1,000 calls, 1,000 copies), because an expanded array keeps each element as an 8-byte datum.
- `Expanded<T>` is linear and requires a read-write pointer. If the caller passed read-only, `DatumGetExpandedArray` copies once and the function owns that copy.
- Returning it passes the read-write pointer. **Whether `x := f(x, ..)` then works in place depends on the major** (RAN, 10,000 appends). On 15 to 17, PL/pgSQL gives a read-write pointer only to `array_append` and `array_prepend` (VERIFIED, `exec_check_rw_parameter` in `pl_exec.c`), so an extension's function copies the array on every call and the loop is quadratic. From 18 it copied at most once, with no support function, because the variable was local and mentioned once. For other cases on 18, an extension can supply a support function for `SupportRequestModifyInPlace`; 05 owns support functions.

Author-defined expanded objects need an `ExpandedObjectMethods` table with two C callbacks, `get_flat_size` and `flatten_into`. `@pg.type(expanded: T)` generates both as nothrow wrappers around Blood over parked state (11.2). P2; the design is recorded so the storage classes in section 9 leave room for it. ASSUMED: TYPES-P8.

## 9. Custom types

### 9.1 Storage classes

| Class | Declared as | SQL | In | Out | Use for |
|---|---|---|---|---|---|
| **fixed** | `@pg.type` on a `@repr(C)`, `Copy`, padding-free struct | `INTERNALLENGTH = n`, `plain` | 0 (`view P`) | 1 | points, ids, small records |
| **flat** | `@pg.type(flat)` on a `@repr(C)` head with an element type | `variable`, `extended` | 0* | builder 0 | vectors, bitmaps, sketches |
| **packed** | `@pg.type(packed)` on any struct with `@derive(bind.Pack)` | `variable`, `extended` | 1, plus the decoder's allocations | 2: pack, then copy | structs with strings, maps, options |

`packed` corresponds to pgrx's default CBOR storage. It is convenient and costs work on every call; the documentation says to measure before choosing it. That `bind.Pack` writes the same bytes on every platform and Blood version is ASSUMED (TYPES-P10). Because the bytes are on disk, PGOOD writes one format byte before them and freezes the encoding with golden files. If Blood changes `Pack`, we vendor the old codec. Changing the struct after values are stored is the author's responsibility, as with any base type.

### 9.2 Flat types

A flat value is a head, an array of elements, and any bytes that follow.

```blood
/// How many elements follow the head. Pure.
pub trait Flat<T> { fn items(h: Self) -> u64; }
@derive(Copy) pub struct FlatRef<H, T> { pub head: view H, pub items: [T], pub rest: [u8] }

@pg.type(name: "vec", flat)
@repr(C, nopad) @derive(Copy)
pub struct VecHead { pub dim: i32, pub flags: i32 }
impl pgood.Flat<f32> for VecHead { fn items(h: VecHead) -> u64 { h.dim.to_u32().to_u64() } }

@pg.fn(name: "vec_dot", immutable, parallel_safe)
@pg.operator(name: "<*>", commutator: "<*>")
pub fn dot(a: pgood.FlatRef<VecHead, f32>, b: pgood.FlatRef<VecHead, f32>) -> f64 { ... a.items[i] ... }
```

`FlatRef` is minted by glue as a parameter. Without the annotations, this RAN (TYPES-P5). The element type is the trait's parameter, because a Blood trait cannot have an associated type.

**Two arrays (STORE-P1, RAN).** The format of [08](08-bloodstore.md), a head, two `u32` arrays, then keys and values, is read in place by author code with no `pgsys.Raw`, no `std.Unsafe` and no effects at all. Arrays of one element type are one array that the author splits, and `rest` holds the bytes:

```blood
impl pgood.Flat<u32> for StoreHead { fn items(h: StoreHead) -> u64 { h.pairs() * 2 } }
Store { key_ends: m.items[..n], value_ends: m.items[n..], keys: m.rest[..k], values: m.rest[k..] }
```

- A lookup copied only the value it returned. A value with a 1-byte header is first copied, at most 126 bytes, to align it.
- **Arrays of different element types are not covered.** Such a type reads the second one from `rest` as bytes.
- The same lookup over a plain `[u8]` parameter, decoding each number with `std.bytes.load_u32_le`, ran at the same speed and needs no alignment copy. It is the way to read a slice of a toasted value, whose arrays may be cut short.

**What glue checks before the author's code runs.** The value is long enough for the head. The count from `items` fits in what is left, by division, so it cannot overflow. The elements are aligned. Anything else is `XX001` (RAN). Offsets stored inside the elements are the author's to check. A bad one traps in a slice and becomes an ERROR: 20,000 random single-byte changes each gave an answer or an error, and no crash (RAN).

The head must begin at an offset that suits its own alignment: with `align: "double"` the generator inserts 4 bytes after the length word. That case has not been run.

### 9.3 Text and binary I/O

```blood
pub trait InOut {
    fn parse(s: str) -> Self fails { Error };
    fn print(x: Self, mut out: str);
}
pub trait Binary {
    fn send(x: Self, mut out: Vec<u8>);
    fn recv(b: [u8]) -> Self fails { Error };
}
```

- Both are pure, so both can be unit-tested and property-tested without a server.
- `parse` reads the `cstring` in place. `print` appends to an owned `str`; glue copies it into a palloc'd `cstring`, one copy.
- A failure in `parse` is a soft error on 16 and later (02, section 3.2).
- For a flat type the trait is `FlatInOut`, whose `parse` receives a `FlatBuilder`, so parsing builds in place.
- `recv` gets the unread part of the `StringInfo` as a view, and glue advances its cursor to the end. Integers are big-endian by convention; a packed type's default is its stored bytes after the format byte.
- **Typmod.** `trait Typmod { fn parse(args: [str]) -> i32 fails { Error }; fn print(m: i32) -> str }`. The cast that applies it is an ordinary `@pg.cast` function with an `i32` and a `bool` argument, checked by 04.
- Without `binary`, the type has no `_send` and `_recv`, and drivers that use binary format fail on it. `pgood check` says so.

### 9.4 Comparison and hashing

04 generates the functions and operator classes from `sql_cmp`. This document defines the hash:

```blood
/// Never changes. Equal under `sql_cmp` must mean equal here.
pub trait StableHash { fn feed(x: Self, mut h: Hasher32); }
```

`Hasher32` and its 64-bit seeded form implement Postgres's own `hash_bytes` and `hash_bytes_extended` in pure Blood. Reasons: they are fixed by on-disk hash indexes and partitioning, they are seedable as `FUNCTION 2` requires, and a one-field type hashes like the built-in type, which allows cross-type hash families. Test: ten million random inputs compared with the C functions. `f64` feeds `-0.0` as `0.0` and every NaN as one value.

`@derive(pgood.StableHash)` needs a deriver for a trait of ours, ASSUMED possible (TYPES-P18); otherwise the generator writes the impl beside `SqlType`. It hashes fields in declaration order; reordering fields then changes the hash, so 04's snapshot records the field order and refuses a silent change.

**Other operator classes.** GiST, GIN, SP-GiST and BRIN support functions are `@pg.fn` functions whose `internal` parameters get typed wrappers: `GistEntry`, `GistSplit`, `GinKeys`, `ConsistentKeys`. The SQL is `@pg.opclass(...)` where 04 supports it, else `@pg.sql`. The entries' keys use the same handles and views. `GistEntry.key<T>()` is a view into the page, valid for the call.

**Sort support.** `@pg.ordered(abbreviate: path)` supplies a pure `fn(view T) -> u64` that agrees with the order. The comparator that Postgres calls is a C function pointer, invoked once per comparison: it is generated in C for by-value and `Pod` scalars and otherwise uses a no-throw entry into Blood. P1, since the plain comparison function already works.

## 10. Calls

### 10.1 The calling convention

Version 1 only. 04 owns the entry point. Two things here:

- **Collation.** `pgood.CallSite` (02) exposes `collation() -> Oid`. A function with a text argument that compares or folds case should use it: `site.compare(a, b)?` calls `varstr_cmp`. Blood's `str` order is by bytes, which is the `C` collation. `pgood check` warns when a non-`C`-safe operator class is built from `str` order.
- **Context.** `cx` is the per-call context, short-lived. Do not free into it.

### 10.2 Defaults, named and variadic arguments

```blood
@pg.fn(name: "clamp", immutable)
pub fn clamp(x: f64, @pg.arg(default: "0") lo: f64, @pg.arg(default: "1") hi: f64) -> f64 { ... }

@pg.fn(name: "join_all", immutable)
pub fn join_all(sep: str, @pg.arg(variadic) parts: pgood.Array<pgood.Text>) -> str needs { pgood.Mem } fails { pgood.Error } { ... }
```

- Defaults are SQL text, evaluated by Postgres. The function receives a value and cannot tell a default from an explicit argument. Blood's own parameter defaults are not used: they would not be visible in SQL. If a Blood default is present on an annotated parameter, that is an error that suggests `@pg.arg`.
- `variadic` on `[T]` or `Array<T>` makes `VARIADIC t[]`. Postgres builds the array: the caller pays one copy.
- `VARIADIC "any"` is `[pgood.Any]`. Glue handles `VARIADIC array` at the call site through `get_fn_expr_variadic`, and spreads the elements. The slice of `Any` lives in a fixed buffer for up to 8 arguments, else in `cx`.
- SQL allows overloading, Blood does not. Two Blood functions may share one `name:`.

### 10.3 Set-returning functions: materialize

```blood
@pg.fn(name: "grid", returns_table: "n, label", stable)
pub fn grid(n: i32, mut out: pgood.Rows<(i32, Option<str>)>) needs { pgood.Mem } fails { pgood.Error } {
    for i in 0..n { out.push((i, if i % 3 == 0 { .None } else { .Some("row $i") }))? }
}
```

RAN on all majors, 10,000 rows with 3,334 NULLs. How it works:

1. The wrapper checks `ReturnSetInfo` and `SFRM_Materialize`, builds the tuplestore in `ecxt_per_query_memory` with `InitMaterializedSRF`, which exists on every supported major.
2. `push` calls `IntoRow.emit_row`, which passes cells to a fixed array; by-reference cells are formed in a **row context** that is reset after each row. One guarded wrapper per row calls `tuplestore_putvalues`.
3. Copies: a `str` column is copied twice, once to add a header and once by the tuplestore. A `Text` column once. By-value columns once.
4. The tuplestore spills to disk at `work_mem`.
5. `push` calls `pgood.check_interrupts()` every 1,024 rows.

`InitMaterializedSRF` checks the expected descriptor against the call. The library also compares each column's OID with the Blood type on the first row and raises `42804`. pgrx relies on the declared SQL for this.

A single-column set uses `Rows<T>` and `returns_table` is optional: `SETOF t`. `Vec<T>` and `Vec<(A, B)>` as result types are accepted too, with glue doing the pushes.

### 10.4 Set-returning functions: one value per call

```blood
@pg.series(name: "fib")
pub struct Fib { a: i64, b: i64, left: i32 }
pub fn fib(n: i32) -> Fib { Fib { a: 0, b: 1, left: n } }
pub fn Fib.next(mut f: Fib) -> Option<i64> { ... }
```

The state is parked in `multi_call_memory_ctx` (section 11.2) and dropped by its callback, so an early `LIMIT` needs no special case. RAN on all majors to completion, with a trap in `next`, and with an early `LIMIT`, a closed cursor and a rescan, each state being dropped once (TYPES-P17).

| | Materialize | Per call |
|---|---|---|
| `SELECT f() ... LIMIT 5` in the target list | computes everything | computes 5 |
| `FROM f() LIMIT 5` | computes everything | also computes everything: a function scan fills a tuplestore either way |
| State between rows | local variables | a struct that owns its data; no anchored handles |
| Arguments | borrowed for the whole run | gone after the first call; copy what you need |
| Cost per row | one wrapper | one entry point |

So the default is materialize. The state cannot hold a `Text` argument: the parking function requires `std.Storable`. An author who needs the argument copies it, or declares a `Keep` beside the state (02, section 6.7).

The two modes are different annotations because the author writes different code. A function that supports only materialize fails in a context that cannot accept a set, with Postgres's standard `0A000`.

### 10.5 Triggers

05 owns `Trigger`, `EventTrigger` and `TriggerResult`. From here they use: `Tuple` for `old_row` and `new_row`, anchored to the call, 0 copies; `row.with(cx, "col", v)?`, one copy of the row; `row.columns<T>` for several columns at once. On `BEFORE UPDATE`, unchanged external values stay as TOAST pointers in `new_row`. They are not detoasted by `with`, because `heap_modify_tuple` copies the pointer.

### 10.6 Casts and operators

Both are `@pg.fn` functions; 04 owns the annotations. Nothing special crosses the boundary. A binary-coercible cast has no function and is only accepted by the tool between types of the same storage class, size and alignment.

### 10.7 Calling SQL functions

| Call | Form | Cost |
|---|---|---|
| A C function in `pgsys` | `pgsys.fn.numeric_add(..)?` with `Raw` | one guard |
| A built-in SQL function, typed | `pgapi.builtins.upper(cx, t, collation)?`: generated by one class rule for every SQL-callable C function (07, section 3.6) | one guard |
| By OID or name | `site.function("public.f(int4)")?` then `f.call<R>(cx, (a, b))?` | lookup once per call site, then one guard |
| Anything | SPI (05) | parse and plan |

`f.call`:

1. Resolves with `regprocedurein` once, stores `FmgrInfo` in the call site's context and drops it on a `PROCOID` or `TYPEOID` invalidation. The next call resolves the name again, so a function that was dropped and recreated is found under its new OID.
2. Compares argument and result type OIDs with the Blood types. Mismatch is `42883` or `42804`.
3. Checks no privileges, as `FunctionCallInvoke` does not. The documentation says so and points to `object_aclcheck`, for an author who calls a function that the user names.
4. For a `STRICT` function with a NULL argument returns NULL without calling, as the executor does.
5. Returns `Option<R>`: `FunctionCall1` and friends raise an internal error on NULL, so the library builds the `fcinfo` itself.

It refuses set-returning functions, aggregates and procedures; use SPI. Collation is `call_with(collation, ..)`, default the call site's.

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

Parking puts the value's own bytes in palloc memory instead. `Held<T>` is one pointer:

```blood
Held.park(cx, move x)? -> Held<T>
Held.take(h) -> Option<T>       // leaves .None behind; .None also if the type tag differs
Held.put(h, move x)
```

- The block holds `Option<T>`. `take` swaps its bytes with those of a local `.None`, so at every moment exactly one place owns the value.
- **A trap between `take` and `put`** leaves `.None`. The value leaks, a later call gets `XX000` "state lost after an earlier failure", and the drop callback finds nothing. No double free. RAN: `bounds_check` inside a step, then the callback ran and the backend answered.
- Blood registers a `MemoryContextCallback` whose function is a generated entry point, `PGOOD_CALLBACK` in 02. It calls `<ext>_drop_state(kind, addr)`, one generated export that switches on the type's number.
- It needs the address of a value on Blood's side. The code takes it from a `Vec` of one element, inside a function that holds the `Vec` as a parameter (rule in 13.1).

RAN on five majors: 300,000 groups in a hash aggregate, each with a `Map` and two rows. The drop callback ran once for each. Another 200,000 states grew the backend by at most 2 MB, against about 152 MB with the callback left out.

What it does not solve: Blood's heap is invisible to Postgres. A hash aggregate decides when to spill from the size of its contexts, so parked states can exceed `work_mem` unnoticed. The SQL gets `SSPACE` from `@pg.aggregate(space: n)`, which the planner uses, and 02's allocation limit is the backstop. A state that must respect `work_mem` should be `flat` or `expanded`.

`Held` relies on moving a value by copying its bytes, which `std.hot` itself does. ASSUMED to stay true: TYPES-P2 keeps it tested.

### 11.3 The functions

```blood
@pg.aggregate(name: "distinct_count", step: seen_step, finish: seen_finish, combine: seen_combine, parallel_safe)
@derive(bind.Pack)
pub struct Seen { words: Map<str, i64> }

pub fn seen_step(mut s: Seen, w: view str) { s.words.insert(w.to_owned(), 1) }
pub fn seen_combine(mut s: Seen, move other: Seen) { ... }
pub fn seen_finish(s: view Seen) -> i64 { s.words.len().to_i64() }
```

| Part | Contract |
|---|---|
| `step` | `mut` state, then the arguments. `Option` arguments make it non-strict. Otherwise NULL rows are skipped by glue: an `internal` state cannot use `STRICT`, which would need a non-null initial value. |
| first row | A flat state is zeroed or made by `init`; a parked state by `Seen.new()` or `init`. |
| `finish` | **Borrows** the state. Used as a window function, Postgres calls it again after more rows (RAN: running counts were right). `final_modify: "read_write"` allows `mut`, and such an aggregate cannot be a window aggregate with a moving frame. |
| no rows | `finish` is called with a fresh state, unless the result is `Option`, which gives NULL. |
| `combine` | Both states are parked or flat in the same context. `other` is consumed. A NULL side returns the other, copied into the right context. |
| `serialize`, `deserialize` | Generated from `bind.Pack` for `internal` states. The bytes start with the library's build id, and a mismatch is error `55000`. Leader and worker are **not** always the same library: a worker loads the file again, and after an upgrade it can be a newer one (V7). Within one build, format stability does not matter. |
| `inverse`, `moving_finish` | Moving-aggregate mode. `inverse` returns `bool`; `false` makes glue return NULL, which tells Postgres to restart the frame. |
| ordered-set | `direct: N` arguments go to `finish` after the state. `pgood.Sorted<T>` is a parked wrapper over `tuplesort`, with `push`, `sort` and `each`; the state is shared if `AggStateIsShared`, so it is finished once and rescanned after. |
| hypothetical-set | As above, plus the flag column that Postgres's own `rank` uses. |
| memory | Anything a step wants to keep in Postgres memory goes to `agg: pgood.AggContext`, an optional parameter that lends the aggregate context. `cx` is reset per row. |

`agg` is lent as `view`, so a `Text` copied into it cannot be stored in a flat state. An aggregate that needs one takes a `Keep` beside its state (02, section 6.7). Storing the anchored handle is refused by the bound on parked state and by `Copy` plus `@repr(C)` checks for flat state.

Step functions called outside an aggregate fail in the glue body, which calls `AggCheckCallContext`.

## 12. Cost

One laptop run each, 18.6 release build, two million short texts unless stated. Indicative only.

| Query | PGOOD | Built-in counterpart |
|---|---|---|
| `sum(slen(v))`, `str` parameter | 99 to 100 ms | `sum(octet_length(v))` 63 to 65 ms |
| the same through `Text` and `as_str()?` | 103 ms | |
| `count(label(v))`, builds a `str` | 174 ms | `count('place: ' \|\| v)` 112 ms |
| `count(distinct)` as a parked `Map` | 267 ms | `count(distinct v)` 372 ms, which sorts |
| `grid(1,000,000)`, two columns | 186 ms | a lateral query of similar shape, 89 ms |
| `sum(fsum(a))`, 20,000 inline arrays of 900 `float8` | 28 to 29 ms; reading the rows alone took 20 ms | |

The overhead per call is about 17 ns here, which includes the entry point. The slowest part of `label` is formatting in Blood's heap and then copying; a builder removes one of the two.

## 13. Implementation

### 13.1 Unsafe code

Everything that forms a view, aims a window or takes an address is in one file, `pgood/src/mint.blood`, about 200 lines: `lend_bytes`, `lend_str`, `lend_slice<T>`, `lend_ref<T>`, `addr_of<T>`. 02's `Held` is in the same file. 00 requires one minting file; this is it.

Rules for that file, each learned from a failure:

1. **Never use an address after the last mention of its owner.** Blood drops a local at its last use. Take addresses only inside a function that receives the owner as a parameter and makes the foreign call itself.
2. The span slot is written and read with no call between.
3. `lend_slice<T>` requires `T: Copy`, checks alignment and checks that `n * size_of<T>()` does not overflow.
4. No generic operation is on a service; generic functions call monomorphic operations.
5. Every function states its lender in `from`.
6. Mint from the anchor field, `t.at`, not from the handle (4.1).
7. A foreign call that moves or frees memory is followed by a write to the handle's field, or sits behind a service operation that takes the handle `mut` (4.5).
8. Give a C function bytes through a parameter of type `[u8]`. A `str` parameter handed straight to a foreign operation counts as kept, and the caller's view is refused (CHECKED).
9. In C, test `VARATT_IS_EXTERNAL` before `VARATT_IS_SHORT`: an external value answers yes to both.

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

### 13.3 Files

```text
pgood/src/
  cell.blood      Cell, FromDatum, FromCell, IntoDatum, IntoRow, Bits, FixedBytes
  mint.blood      the only std.Unsafe view code
  text.blood  bytes.blood  array.blood  expanded.blood  tuple.blood
  datetime.blood  numeric.blood  json.blood  jsonb.blood  range.blood
  net.blood  geo.blood  ids.blood  enums.blood  any.blood
  build.blood     builders
  custom.blood    InOut, Binary, Flat, Packed, StableHash
  srf.blood  agg.blood  call.blood
  args.blood      arg_* and ret_* helpers called by glue
```

### 13.4 Versions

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

### 13.5 Failure modes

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

`probes/run types` reproduces this section. Each probe has a control: a copy that must be recognized as one, a drop callback left out, a read past the end, or an accepted weak form.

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
| TYPES-P7 | Do P1 to P4 hold on Linux x86-64 and arm64? | the same suite | same results | per-platform layout self-test; positional writes only |
| TYPES-P8 | Can generated no-throw callbacks implement an expanded object? | an integer-list type grown in a PL/pgSQL loop, 100,000 steps | linear time | no author-defined expanded types in 1.0 |
| TYPES-P9 | Is a pure Blood `jsonb` reader equal to `JsonbIterator`? | walk 100,000 generated documents both ways, on 15 and 19 | same event streams | one batched wrapper per node |
| TYPES-P10 | Is `bind.Pack` output the same in dev and release, across OSes and Blood versions? | golden files | identical bytes | our own codec for stored types |
| TYPES-P11 | Does `Expanded<f64>` pass a read-write array through Blood? Reading through `[f64]` and PL/pgSQL's side of it are settled (8.3, `arrays`). | PL/pgSQL loop with 10,000 appends, on 18 | at most one copy | flatten once per call, documented |
| TYPES-P12 | Do combine, serialize, moving and ordered-set forms work with parked state? | `Seen` with two workers; a moving frame; `percentile` | equal to serial and to built-ins | `flat` or `sql` state only for those |
| TYPES-P15 | Do conversions work in `LATIN1` and `SQL_ASCII` databases? | P1's text cases in each | table 5.3 | bytes only outside UTF-8 |
| TYPES-P16 | Can `Tuple` keep a pinned descriptor and release it at context reset, with no leak warning on an assert build? | a composite argument in 100,000 rows | no warning | copy the descriptor into `cx` once per call site |
| TYPES-P18 | Can `pgood` supply a deriver for its own trait, usable from an author's package? | `@derive(pgood.StableHash)` on a struct in another package | compiles; hash equals the hand-written one | the generator writes the impl |
| TYPES-P19 | Do enum maps, `site.function` and static plans survive drop and recreate of the type or function in one session? | call, `DROP EXTENSION`, `CREATE EXTENSION`, call again | right answers; the counter shows one re-resolution | resolve by name on every call, or clear all caches on any `TYPEOID` message |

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
| TYPES-W1 | Move the probes to `probes/types/` with negative controls | AR-1 | one command reproduces section 14's results |
| TYPES-W2 | `mint.blood` for views and addresses | RUNTIME-W5, BINDINGS-W6 | rules 1 to 5 of 13.1 each have a test |
| TYPES-W3 | `cell.blood`, `args.blood`, by-value and `Fixed` types | TYPES-W2, CODEGEN-W4 | round trips for every `Bits` and `Fixed` row |
| TYPES-W4 | `Text`, `Bytea`, encodings, slices | TYPES-W2, RUNTIME-W5 | copy-count tests; P15 closed |
| TYPES-W5 | Builders with positional writes | TYPES-W4 | `fill` within 20 percent of C at 1,000 elements on a release server; zero extra copies asserted |
| TYPES-W6 | `Array`, `AnyArray`, expanded arrays | TYPES-W4 | P11 closed; the PL/pgSQL loop is linear on 18 and later |
| TYPES-W7 | `Tuple`, `TupleBuilder`, `@pg.composite` support | TYPES-W4, CODEGEN-W5 | P16 closed; works with added and dropped columns |
| TYPES-W8 | Dates and times | TYPES-W3 | agreement tests over the full range on each major |
| TYPES-W9 | `Numeric`, `Decimal` | TYPES-W4 | agrees with `numeric` arithmetic on generated values |
| TYPES-W10 | `Json`, `Jsonb` reader and writer | TYPES-W4 | P9 closed |
| TYPES-W11 | Ranges, multiranges, network, geometric, bit types | TYPES-W3, TYPES-W4 | round trips |
| TYPES-W12 | Enums, domains, `Any` | TYPES-W3, API-10 | P19 closed; `ADD VALUE` in another session is seen; wrong result types are refused |
| TYPES-W13 | Custom types: fixed, flat, packed, I/O, `StableHash` | TYPES-W5, CODEGEN-W5 | P10 closed; dump and restore, and binary `COPY`, round-trip |
| TYPES-W14 | `Rows`, `@pg.series` | TYPES-W4, RUNTIME-W7, CODEGEN-W5 | early `LIMIT` drops the state; a million rows spill without memory growth |
| TYPES-W15 | Aggregates: flat and parked state, combine, moving, ordered-set | TYPES-W3, RUNTIME-W7, RUNTIME-W9, CODEGEN-W5 | P12 closed; 1,000,000 groups with parked state |
| TYPES-W16 | `site.function` | TYPES-W3, API-10 | NULL and strictness match the executor |
| TYPES-W17 | GiST, GIN, SP-GiST, BRIN and sort-support wrappers | TYPES-W13, CODEGEN-W6 | one example index of each kind passes `amcheck` where it applies |
| TYPES-W18 | Benchmarks for section 12 on a quiet machine, with C equivalents | TYPES-W4, TYPES-W14, TYPES-W15 | recorded per release |

Order: W1, W2, W3, W4 first. They unblock 04's glue and 05's SPI.

## 17. Interfaces and conflicts

### 17.1 Needed from other specs

| From | What |
|---|---|
| 01 | `NullableDatum`; a generated include header that covers `varatt.h` and `tuplestore.h` per major; `typlen`, `typalign` and OIDs of built-in types as constants; the nothrow class for the varlena macros |
| 02 | `Held<T>` and `Keep`; the callback entry point; `CallSite` with collation, call-site cache and expression types |
| 04 | The extended `Pass` set; `@pg.series`, `@pg.type(flat \| packed)`, `trust_domain`, `space:`, `@pg.other`; generated impls of `Labels`, `FromRow` and `IntoRow`; the `<ext>_drop_state` export |
| 05 | Syscache invalidation for enums and functions; SPI rows and slots use `FromCell` |
| 06 | Copy counters in test builds; databases in three encodings; value generators for every type in 7.1 |

### 17.2 Conflicts with the architecture, all adopted

00 now says what the last column proposes.

| # | 00 says | Evidence | Proposed change |
|---|---|---|---|
| Y1 | 4.3: `Text` is not `Copy`, and the contract has authors `move` an argument to return it | Generic holders reject it: `moved_read_param` (TYPES-P4) | Anchored handles are `Copy`; linear types stay linear |
| Y2 | 6.4.4: glue calls `FromDatum` and `IntoDatum` on the spelled type | Traits are pure. Same as 04's X1 and 05's item 4 | Section 3. The three documents agree on the result |
| Y3 | 4.3, contract 1: the author function takes `cx` for any returned Postgres memory | `str`, `Vec<T>` and by-value results need no `cx`, and most functions return those | Say `cx` is needed only to return a handle |
| Y4 | 9: 05 decides set-returning functions | 05's section 16 also gives them to 03 | Change the table |
| Y5 | A15 open: are anchors sound through generics, `Option` and `Map`? | CHECKED for those; not for every enum payload | Mark partly answered |

### 17.3 Conflicts with other specs, settled

- **Where Blood state lives** (02, 04): `Held<T>` everywhere, with a type tag and a busy mark added so it keeps the checks that `std.hot` offered. 02 owns it.
- **`Pass`** (04): the full set of section 3.2, and `view P` is minted with no copy.
- **`Pod`** (04): a hand-written `SqlType` that maps onto `uuid` or `timetz` must be `Fixed` (7.3).
- **Names** (05): SPI's result is `SpiRows`; `Rows<T>` is the set-returning sink. `FromCell` is defined here.

### 17.4 For the upstream list

Added to 00's list:

- **U9**: generic operations on services. Removes the gap in 4.4.
- **U10**: accept `for w in s.split(..)` and `split_views` when `s` is a `view str`. Today both are refused although the same code on a `str` parameter passes.

## 18. Rejected alternatives

| Alternative | Why not |
|---|---|
| Convert everything to owned Blood values | Fails R6. |
| One `Datum` type with `get<T>()` as the main interface | Moves type errors to run time. Kept as `Any`, where SQL itself is dynamic. |
| `PG_GETARG_*` in C with typed bodies | 04 rejected it: C would need the resolved types. |
| A cache that detoasts each argument once per call, invisibly | Hides the cost and keeps the copy alive. `flat()` says it in the code. |
| Always detoast on entry | Wastes work for functions that only test NULL, return the argument or read a header. |
| Reading `numeric` digits directly | Private layout; a change would corrupt values silently. |
| `std.time.Timestamp` for `timestamptz` | Cannot hold valid values (7.2). |
| CBOR for packed types, as pgrx | `pkg/cbor` exists and would work. Field names in every value cost space, and the self-description is not used. An author can still choose it by writing `FromCell`. |
| Value-per-call as the default for sets | Slower per row, state cannot borrow, and no gain in `FROM`. |
| Growing a `Vec` into palloc memory through its header | A `push` past capacity would call Blood's `realloc` on a palloc pointer. The window is only ever lent as a slice. |
