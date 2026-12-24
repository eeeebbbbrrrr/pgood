# Reference

<!-- Made from the sources of aorta by `aorta show aorta`. Do not edit. -->

All that `aorta` itself offers. A `?` behind a signature says that the call can fail, so that it needs a `?` in your code too. `aorta show NAME` prints everything about one of these, with what the calling function `needs`, and knows Postgres's own functions as well. How things are used together is in the [other pages](README.md), and in the [recipes](recipes.md).

`Vec`, `Map`, `str`, sorting, numbers and JSON are not here: they are of Blood's own library, `std`. `aorta show std` prints its everyday part, `aorta show Vec` or `aorta show std.text` one type or namespace, and [Blood's guide](https://github.com/anomalyco/blood/tree/HEAD/docs/guide) explains the language.

## Memory, and values made in it

**`aorta.Context`** Memory that Postgres frees all at once. There are only views of one, and the address of a view is the C pointer. The `Cell` says that others change what is there.

- `Context.text_builder(cx: Context, room: u64) -> TextBuilder` ?: `room` is a guess at its length in bytes. A guess that is too low costs a move or two.
- `Context.bytea_builder(cx: Context, room: u64) -> ByteaBuilder` ?: The same for bytes: `room` is a guess at their number.
- `Context.new_array<T: Shaped + Flat + Copy>(cx: Context, n: u64) -> NewArray<T>` ?: An array of `n` elements to write in place, for a type of a fixed size.
- `Context.function(cx: Context, name: view str) -> Function` ?: `name` is written as in `'..'::regprocedure`, with the types of the arguments: `"lower(text)"`. Without a schema, the `search_path` decides. A function that returns a set, an aggregate and a procedure are refused: they need SPI.
- `Context.cursor<A: Arguments>(cx: Context, sql: view str, args: A) -> Cursor` ?: Opens a cursor for a query that reads. It sees what was written before this, and nothing that is written later. It does not see the transition tables of a trigger: `rows` does. It ends with the transaction: a procedure that commits meanwhile takes `p.cursor`.
- `Context.scroll_cursor<A: Arguments>(cx: Context, sql: view str, args: A) -> Cursor` ?: The same, for `fetch_back`, `move_by` with less than 0, and `move_to`. Postgres may have to keep all rows for it.
- `Context.find_cursor(cx: Context, name: view str) -> Cursor` ?: An open cursor by its name, such as a `refcursor` that a function in PL/pgSQL gave: an argument that is a `view str`. If there is none, that is an error (34000).
- `Context.each<A: Arguments>(cx: Context, sql: view str, args: A, body: (Row) -> () fails E)` ?: Calls `body` with each row of a query, of which only some are in memory at a time. A row is there until `body` returns.
- `Context.inet(cx: Context, text: view str) -> Inet` ?: Text that is no address is Postgres's own error.
- `Context.cidr(cx: Context, text: view str) -> Inet` ?: The same for a `cidr`, whose address has no bits beyond the network's. The function needs `@pg.fn(returns: "cidr")`.
- `Context.jsonb(cx: Context, text: view str) -> Jsonb` ?: Makes a `jsonb` of JSON text, such as `std.json.encode` writes. Text that is not JSON is Postgres's own error.
- `Context.jsonb_of<T: IntoJson>(cx: Context, x: T) -> Jsonb` ?: Makes a `jsonb`: `cx.jsonb_of(o)?`. No JSON text is written or read for it.
- `Context.child(cx: Context) -> Child` ?: A child context, for as long as you want: `let scratch = cx.child()?`, then `defer scratch.delete()`. What has to outlast it is copied first, with `copy_to(cx)`. The compiler refuses to let it out otherwise.
- `Context.scratch<T>(cx: Context, body: Context -> T from { body } fails E) -> T` ?: Runs `body` with a context that is deleted afterwards. What is made there cannot leave it; copy it to `cx` first.
- `Context.enter<T>(cx: Context, body: () -> T from { body } fails E) -> T` ?: Makes `cx` the current context while `body` runs, for functions of `pgsys` that allocate there.
- `Context.used(cx: Context) -> u64`: Bytes that Postgres has set aside for this context and its children.
- `Context.text(cx: Context, s: str) -> Text` ?: A `text` in this context: one copy.
- `Context.bytes(cx: Context, b: [u8]) -> Bytea` ?: A `bytea` in this context: one copy.
- `Context.c_string(cx: Context, s: str) -> view pgapi.CString` ?: A C string in this context, in the server's encoding, for a function of `pgapi`: `pgapi.Transaction.get_namespace_oid(cx.c_string("public")?, false)?`. A zero byte would end it, so that becomes `\0`.
- `Context.name(cx: Context, s: str) -> Name` ?: A `name` in this context. More than 63 bytes are an error.
- `Context.raw(cx: Context) -> std.ffi.MutPtr<pgsys.MemoryContextData>`: The C pointer, for a function of `pgsys` that takes a context.
- `Context.place<T: Copy>(cx: Context, move x: T) -> std.ffi.MutPtr<T>` ?: Copies `x` into the context, for Postgres to keep: `cx.place(pgsys.GISTENTRY { key, ..old })?`.
- `Context.place_all<T: Copy>(cx: Context, xs: [T]) -> std.ffi.MutPtr<T>` ?: Copies a list, one element after the other, as C wants an array.
- `Context.zeroed<T: Copy>(cx: Context) -> std.ffi.MutPtr<T>` ?: A struct of which every byte is 0.
- `Context.numeric(cx: Context, text: view str) -> Numeric` ?: A `numeric` from text, as SQL reads it: `cx.numeric("1.19")?`. Text that is no number is Postgres's own error.
- `Context.numeric_of(cx: Context, n: i64) -> Numeric` ?: A `numeric` of a whole number.
- `Context.numeric_of_f64(cx: Context, x: f64) -> Numeric` ?: Of the 15 digits that a `float8` is sure of, as in SQL.
- `Context.prepared(cx: Context, sql: view str) -> Prepared`: A statement whose plan is kept until the session ends, for a function that is called for each row. The first call makes the plan, and later ones find it by the text and the types of the values. Postgres makes it anew when a table changes. About 250 plans are kept, and then the one that was used longest ago makes room. So this is for a text that is the same each time. For one that is put together for each call, `cx.rows` is cheaper.
- `Context.value<A: Arguments, T: Element + Shaped + Copy>(cx: Context, sql: view str, args: A) -> Option<T>` ?: The first column of the first row: `let n: Option<i64> = cx.value("select count(*) from t", ())?`. It is `.None` for NULL and also if there is no row; to tell them apart, ask with `rows`. Nothing else of the query stays in `cx`, so this can be called in a long loop. A text or the like is there as long as `cx`. A statement that writes may give one row or none: `insert .. returning id`. More are an error, P0003.
- `Context.rows<A: Arguments>(cx: Context, sql: view str, args: A) -> [Row]` ?: Every row that a query finds. They stay where SPI has put them, until `cx` ends. In a loop, ask in a context that ends each time: `cx.scratch() { cx => .. }`. The statement may write: `insert .. returning`, `select .. for update`. In a `stable` or `immutable` function it only reads.
- `Context.run<A: Arguments>(cx: Context, sql: view str, args: A) -> u64` ?: Runs a statement that may write, and gives the number of rows that it wrote, deleted or found.
- `Context.execute<A: Arguments>(cx: Context, sql: view str, args: A) -> Outcome` ?: Runs a statement of any kind, such as one that a user typed, and tells what came of it.
- `Context.quote_ident(cx: Context, name: view str) -> view str` ?: A name for the text of a query, in quotes if it needs them: `my_table`, `"My table"`.
- `Context.quote_literal(cx: Context, s: view str) -> view str` ?: A text for a statement that takes no `$1`, such as `create role`: `'It''s'`.
- `Context.range<T: Ranged + IntoCell + Copy>(cx: Context, lower: RangeBound<T>, upper: RangeBound<T>) -> Range<T>` ?: Makes a range. It is empty if nothing lies between the bounds. A lower bound above the upper one is Postgres's error.
- `Context.empty_range<T: Ranged>(cx: Context) -> Range<T>` ?: The range in which nothing lies.

**`aorta.Child`** A context of your own, below another. It must be ended: with `delete`, or with `keep`.

- `Child.cx(c: Child) -> view Context`: The context itself, to make things in.
- `Child.reset(mut c: Child)`: Frees what is in it, and keeps the context.
- `Child.delete(move c: Child)`: Frees the context and all that is in it.
- `Child.keep(move c: Child, longer: Context) -> view Context`: Puts it under `longer`, with all that is in it. From now on it ends when `longer` does.

## Errors

**`aorta.Error`** An error, with the fields that Postgres has for one. Most need two of them: `Error.new(pgsys.ERRCODE_CHECK_VIOLATION, "...")`. For more, write `Error { state: .., message: .., hint: .. }`. Every SQLSTATE is in `pgsys` under the name that it has in C. An error that comes from Postgres is a copy, and `raised`. The original waits, and goes back unchanged if the copy does.

- `state: i32`
- `raised: bool = false`
- `message: str`
- `detail: str = ""`
- `detail_log: str = ""`
- `hint: str = ""`
- `context: str = ""`
- `schema: str = ""`
- `table: str = ""`
- `column: str = ""`
- `datatype: str = ""`
- `constraint: str = ""`
- `query: str = ""`
- `file: str = ""`
- `function: str = ""`
- `line: i32 = 0`
- `cursor: i32 = 0`
- `position: i32 = 0`
- `hide_stmt: bool = false`
- `hide_ctx: bool = false`
- `added: str = ""`: What `during` added to an error from Postgres.
- `Error.new(state: i32, message: view str) -> Error`: An error with an SQLSTATE and a message. `pgsys` has the states: `pgsys.ERRCODE_CHECK_VIOLATION`.
- `Error.sqlstate(e: Error) -> str`: The SQLSTATE as users see it: "22012".
- `Error.during(move e: Error, line: view str) -> Error`: Adds a line that says what was going on: `catch { e => fail e.during("while reading row $n") }`. Users see it as CONTEXT.
- `Error.located(move e: Error, p: std.ffi.MutPtr<pgsys.ParseState>, location: i32) -> Error` ?: Says where in the statement the mistake is, so that psql points at it. `location` is that of a node, such as `pgsys.exprLocation(e)?`; one that is not known is -1, and then nothing is said.
- `sqlstate(code: str) -> i32`: The number for an SQLSTATE of your own, such as "MY001".
- `bad_input(name: view str, text: view str) -> Error`: For a literal that `parse` cannot read, with the words of Postgres: `fail aorta.bad_input("version", text)`.
- `recover(move e: Error)` ?: Says that the caller has dealt with `e`, so nothing is raised when Blood returns. A cancel stays, and comes back as the failure, so that `?` ends a loop that recovers from bad rows.
- `discard(move e: Error)`: Drops the waiting error, whatever it is: for the top of a worker's loop, once its transaction has been aborted.
- `c_text(p: u64) -> str`: The text at `p`, which may be NULL. After an error it is not safe to ask Postgres for a conversion, which may read catalogs: what is not UTF-8 becomes U+FFFD. Only the copy has it; the original keeps its bytes.
- `set_null()`: The result of this call is NULL.

## Messages

- `notice(m: str)` ?: A NOTICE: `aorta.notice("$n rows")?`.
- `warning(m: str)` ?: A WARNING.
- `info(m: str)` ?: A message of level INFO, which the client always gets.
- `debug(m: str)` ?: A message of level DEBUG1.
- `log(level: Level, r: Error)` ?: Every field of `r` reaches the client or the log, as with an error.
- `logs(level: Level) -> bool`: Whether anybody would see it. Ask first if the message is expensive to make.

**`aorta.Level`** There is no `Fatal`: it would end the process with Blood's frames still on the stack.

- `Debug5`
- `Debug4`
- `Debug3`
- `Debug2`
- `Debug1`
- `Log`
- `LogServerOnly`
- `Info`
- `Notice`
- `Warning`

## Text and bytes

**`aorta.Text`** SQL `text`.

- `Text.as_str(move t: Text) -> view str` ?: The text itself, without a copy if it is inline. If it is not, each call fetches it again: use `inline` to do so once.
- `Text.size(move t: Text) -> u64` ?: Its length in bytes, for which nothing is fetched or decompressed.
- `Text.inline(move t: Text, cx: Context) -> Text` ?: The same value, fetched and decompressed if it has to be.
- `Text.copy_to(move t: Text, cx: Context) -> Text` ?: A copy that lives as long as `cx`.
- `Text.slice(move t: Text, cx: Context, from: u64, len: u64) -> Text` ?: `len` characters from character `from`, counted from 0, or as many as there are.
- `Text.bytea(move t: Text) -> Bytea`: Its bytes, in the encoding of the database. So a large text can be read in pieces: `t.bytea().slice(cx, at, 65536)?`.
- `Text.varchar(move t: Text) -> Varchar`: The same value as a `varchar`.
- `Text.bpchar(move t: Text) -> BpChar`: The same value as a `char(n)`.
- `Text.from_datum(cx: Context, d: pgsys.Datum) -> Text`: `d` must be of this SQL type, and last as long as `cx`.
- `Text.datum(t: Text) -> pgsys.Datum`: As a Datum, for the functions of `pgsys` and `pgapi`.

**`aorta.Varchar`** SQL `varchar`. `t.varchar()` makes one of a `Text`, and `v.text()` is the way back.

- `Varchar.text(move t: Varchar) -> Text`: The same value as a `text`.

**`aorta.BpChar`** SQL `char(n)`, with its padding.

- `BpChar.text(move t: BpChar) -> Text`: The same value as a `text`, with its padding.

**`aorta.Name`** SQL `name`: an identifier of at most 63 bytes.

- `Name.as_str(move n: Name) -> view str` ?: The identifier as text.
- `Name.from_datum(cx: Context, d: pgsys.Datum) -> Name`: `d` must be a `name`, and last as long as `cx`.
- `Name.datum(n: Name) -> pgsys.Datum`: As a Datum, for the functions of `pgsys` and `pgapi`.

**`aorta.Bytea`** SQL `bytea`.

- `Bytea.as_bytes(move b: Bytea) -> [u8]` ?: The bytes, without a copy if they are inline. If they are not, each call fetches them again: use `inline` to do so once.
- `Bytea.size(move b: Bytea) -> u64` ?: Its length in bytes, for which nothing is fetched or decompressed.
- `Bytea.inline(move b: Bytea, cx: Context) -> Bytea` ?: The same value, fetched and decompressed if it has to be.
- `Bytea.copy_to(move b: Bytea, cx: Context) -> Bytea` ?: A copy that lives as long as `cx`.
- `Bytea.slice(move b: Bytea, cx: Context, from: u64, len: u64) -> Bytea` ?: `len` bytes from `from`, or as many as there are. Of a value stored elsewhere without compression, only these are read.
- `Bytea.from_datum(cx: Context, d: pgsys.Datum) -> Bytea`: `d` must be a `bytea`, and last as long as `cx`.
- `Bytea.datum(b: Bytea) -> pgsys.Datum`: As a Datum, for the functions of `pgsys` and `pgapi`.

**`aorta.TextBuilder`** A `text` still being written: `let b = cx.text_builder(64)?`, then `b.push("..")?`, and `b.finish()?`.

- `TextBuilder.push(mut b: TextBuilder, s: str)` ?: Adds text at the end.
- `TextBuilder.push_int(mut b: TextBuilder, n: i64)` ?: Adds a number, in decimal digits.
- `TextBuilder.len(b: TextBuilder) -> u64`: Its length in bytes so far.
- `TextBuilder.finish(move b: TextBuilder) -> Text` ?: The finished value, which is not copied again.

**`aorta.ByteaBuilder`** A `bytea` still being written.

- `ByteaBuilder.push(mut b: ByteaBuilder, x: [u8])` ?: Adds bytes at the end.
- `ByteaBuilder.set_at(mut b: ByteaBuilder, from: u64, x: [u8])`: Writes over what is there, for a length or a checksum that is known only later. It must lie within what was pushed.
- `ByteaBuilder.len(b: ByteaBuilder) -> u64`: Its length in bytes so far.
- `ByteaBuilder.finish(move b: ByteaBuilder) -> Bytea`: The finished value, which is not copied again.

**`aorta.Collation`** As a parameter of a function, a set or an aggregate it is no argument in SQL. `oid` is 0 if Postgres could not decide, or if no argument has a type with a collation. For a function of SQL: `f.collated(c.oid)`.

- `oid: pgsys.Oid`
- `Collation.database() -> Collation`: That of the database, for a place where Postgres gives none, such as a trigger.
- `Collation.compare(move c: Collation, a: view str, b: view str) -> i32` ?: Below, equal to or above 0, as `<`, `=` and `>` of SQL have it. Texts with other bytes can be equal, if the collation is not deterministic. If Postgres could not decide on a collation, this is its error 42P22.

## Numbers

**`aorta.Numeric`** A `numeric` as Postgres passed it: a handle, which costs nothing to pass on.

- `Numeric.from_datum(cx: Context, d: pgsys.Datum) -> Numeric`: `d` must be a `numeric`, and last as long as `cx`.
- `Numeric.datum(move n: Numeric) -> pgsys.Datum`: As a Datum, for the functions of `pgsys` and `pgapi`.
- `Numeric.read(move n: Numeric) -> Digits` ?: The digits: `n.read()?.to_i64()`.
- `Numeric.to_owned(move n: Numeric) -> OwnedNumeric` ?: A copy that owns its bytes.
- `Numeric.compare(a: Numeric, b: Numeric) -> std.Ordering` ?: Postgres's order: NaN equals itself and is above everything else.
- `Numeric.plus(a: Numeric, b: Numeric, cx: Context) -> Numeric` ?: The sum, exact as in SQL.
- `Numeric.minus(a: Numeric, b: Numeric, cx: Context) -> Numeric` ?: The difference.
- `Numeric.times(a: Numeric, b: Numeric, cx: Context) -> Numeric` ?: The product.
- `Numeric.over(a: Numeric, b: Numeric, cx: Context) -> Numeric` ?: With as many decimals as SQL's `/` gives. Division by zero is an error.
- `Numeric.round(a: Numeric, decimals: i32, cx: Context) -> Numeric` ?: To so many decimals, halves away from zero.

**`aorta.Digits`** What a `numeric` says, over its own bytes. Nothing is computed until it is asked for.

- `Digits.to_i64(n: Digits) -> Option<i64>`: `.None` if it has a fraction, or does not fit.
- `Digits.to_f64(n: Digits) -> f64`: The nearest `f64`.
- `Digits.text(n: Digits) -> str`: All its decimals, as Postgres prints it.
- `Digits.equals(a: Digits, b: Digits) -> bool` ?: Whether the two are equal, as with SQL's `=`: 1.0 equals 1, and NaN itself. It is no `==`, because Postgres compares, and that can fail.
- `Digits.special(n: Digits) -> Option<str>`: The three values that are no number, as Postgres writes them.
- `Digits.is_nan(n: Digits) -> bool`: Whether it is `NaN`.

**`aorta.OwnedNumeric`** A `numeric` that owns its bytes, for what outlives a call: the state of an aggregate, a cache, a type of your own.

- `OwnedNumeric.lend(n: OwnedNumeric, cx: Context) -> Numeric` ?: The value again, to compute with: one copy into `cx`.

## Dates and times

**`aorta.Date`** SQL `date`: days since 2000-01-01.

- `days: i32`
- `Date.to_std(d: Date) -> Option<std.time.Date>`: `.None` for an infinity.
- `Date.from_std(d: std.time.Date) -> Date`: The same day.
- `Date.is_finite(d: Date) -> bool`: Whether it is no infinity.
- `Date.infinity() -> Date`: SQL's `infinity`.
- `Date.minus_infinity() -> Date`: SQL's `-infinity`.

**`aorta.Time`** SQL `time`: microseconds since midnight.

- `us: i64`

**`aorta.Timestamp`** SQL `timestamp`, without a time zone: microseconds since 2000-01-01.

- `us: i64`
- `Timestamp.to_std(t: Timestamp) -> Option<std.time.Timestamp>`: `.None` for an infinity, and outside the years 1677 to 2262, which are all that Blood's nanoseconds reach.
- `Timestamp.from_std(t: std.time.Timestamp) -> Timestamp`: Rounds down to a microsecond.
- `Timestamp.date(t: Timestamp) -> Date`: The day that it is in. An infinity stays one.
- `Timestamp.is_finite(t: Timestamp) -> bool`: Whether it is no infinity.
- `Timestamp.infinity() -> Timestamp`: SQL's `infinity`.
- `Timestamp.minus_infinity() -> Timestamp`: SQL's `-infinity`.

**`aorta.TimestampTz`** SQL `timestamptz`: microseconds since 2000-01-01 in UTC.

- `us: i64`
- `TimestampTz.to_std(t: TimestampTz) -> Option<std.time.Timestamp>`: `.None` for an infinity, and outside the years 1677 to 2262.
- `TimestampTz.from_std(t: std.time.Timestamp) -> TimestampTz`: Rounds down to a microsecond.
- `TimestampTz.is_finite(t: TimestampTz) -> bool`: Whether it is no infinity.
- `TimestampTz.infinity() -> TimestampTz`: SQL's `infinity`.
- `TimestampTz.minus_infinity() -> TimestampTz`: SQL's `-infinity`.

**`aorta.Interval`** SQL `interval`. It has no order and no `==`, because in SQL a month equals 30 days.

- `us: i64 = 0`
- `days: i32 = 0`
- `months: i32 = 0`

## Arrays

**`aorta.Array`** An array as Postgres passed it.

- `Array.len<T>(move a: Array<T>) -> u64` ?: How many elements it has, in all dimensions together.
- `Array.dims<T>(move a: Array<T>) -> [i32]` ?: The length of each dimension. An empty array has none.
- `Array.lower_bounds<T>(move a: Array<T>) -> [i32]` ?: Where the subscripts of each dimension begin: 1, unless somebody chose otherwise.
- `Array.inline<T>(move a: Array<T>, cx: Context) -> Array<T>` ?: The same value, fetched and decompressed if it has to be. Every other operation does that again each time.
- `Array.get<T: Element + Shaped + Copy>(move a: Array<T>, i: u64) -> Option<T>` ?: Element `i`, from 0, in the order in which they are stored. `.None` for NULL, and past the end. For all of them use `each`: unless elements have a fixed size and none is NULL, this has to walk from the first one.
- `Array.each<T: Element + Shaped + Copy>(move a: Array<T>, body: Option<T> -> () fails E)` ?: Every element, in the order in which they are stored. `.None` for NULL.
- `Array.to_vec<T: Element + Shaped + Copy>(move a: Array<T>) -> Vec<Option<T>>` ?: The same as a list. Elements such as `Text` stay where they are, in the array.
- `Array.datum<T>(a: Array<T>) -> pgsys.Datum`: As a Datum, for the functions of `pgsys` and `pgapi`.

**`aorta.NewArray`** An array still being written: `n` elements, all zero at first, and none of them NULL.

```blood
let out = cx.new_array<f64>(a.len())?
out.fill() { x => for i in 0..a.len() { x[i] = a[i] * 2.0 } }?
out.finish()
```

- `NewArray.fill<T: Flat + std.Storable>(mut a: NewArray<T>, body: (mut [T]) -> () fails E)` ?: Lends the array as `mut [T]`.
- `NewArray.finish<T>(move a: NewArray<T>) -> Array<T>`: The finished value, which is not copied again.

**`aorta.Elements`** The elements of an array, in the order in which they are stored: one word each, and which are NULL.

- `words: [u64]`
- `nulls: [bool]`

**`aorta.Extent`** How many elements it has, and in each dimension its length and where its subscripts begin.

- `len: u64`
- `dims: [i32]`
- `lower_bounds: [i32]`

## Ranges

**`aorta.Range`** A range as Postgres passed it: a handle.

- `Range.datum<T>(r: Range<T>) -> pgsys.Datum`: As a Datum, for the functions of `pgsys` and `pgapi`.
- `Range.read<T: Element + Shaped + Copy>(move r: Range<T>) -> RangeOf<T>` ?: The bounds. A `Numeric` in them is a handle into the range. If the range is compressed or stored elsewhere, each call fetches it again: call it once.

**`aorta.RangeOf`** What is in a range. Postgres writes a range of `i32`, `i64` or `Date` as `[lower, upper)`, however it was made.

- `Empty`
- `Span { lower: RangeBound<T>, upper: RangeBound<T> }`

**`aorta.RangeBound`** One end of a range.

- `Unbounded`
- `Inclusive(T)`
- `Exclusive(T)`

## JSON

**`aorta.Jsonb`** SQL `jsonb`, as Postgres passed it. `read` tells what is in it.

- `Jsonb.from_datum(cx: Context, d: pgsys.Datum) -> Jsonb`: `d` must be a `jsonb`, and last as long as `cx`.
- `Jsonb.datum(j: Jsonb) -> pgsys.Datum`: As a Datum, for the functions of `pgsys` and `pgapi`.
- `Jsonb.read(move j: Jsonb) -> Json` ?: The value itself. If it is compressed or stored elsewhere, each call fetches it again: call it once.

**`aorta.Json`** One value in a `jsonb`. It lives as long as the `Jsonb`, and text in it is a view.

- `Null`
- `Bool(bool)`
- `Number(Digits)`
- `Text(view str)`
- `List(JsonList)`
- `Object(JsonObject)`
- `Json.jsonb(j: Json, cx: Context) -> Jsonb` ?: Any part of a document as a `jsonb` of its own, or one that you make: `aorta.Json.Text("new").jsonb(cx)?`.
- `Json.text(j: Json) -> str` ?: The JSON text, as SQL prints it.
- `Json.equals(a: Json, b: Json) -> bool` ?: Whether the two are equal, as with SQL's `=`: 1.0 equals 1. It is no `==`, because Postgres compares, and that can fail.
- `Json.get(move j: Json, key: view str) -> Option<Json>` ?: The value of `key`, or `.None` if this is no object or has no such key.
- `Json.at(move j: Json, i: u64) -> Option<Json>` ?: Element `i`, or `.None` if this is no list or a shorter one.
- `Json.as_str(move j: Json) -> Option<view str>`: The text, or `.None` if it is something else.
- `Json.as_bool(j: Json) -> Option<bool>`: The truth value, or `.None` if it is something else.
- `Json.as_i64(j: Json) -> Option<i64>`: The number, or `.None` if it is something else, has a fraction or does not fit.
- `Json.as_f64(j: Json) -> Option<f64>`: The number, or `.None` if it is something else.

**`aorta.JsonObject`** An object in a `jsonb`. Nothing of it is read until it is asked for.

- `JsonObject.len(o: JsonObject) -> u64`: How many keys it has.
- `JsonObject.entry(move o: JsonObject, i: u64) -> Option<(view str, Json)>` ?: Key and value number `i`. Postgres keeps short keys before long ones, and those of one length in the order of their bytes.
- `JsonObject.get(move o: JsonObject, key: view str) -> Option<Json>` ?: The value of a key, found by halving.
- `JsonObject.jsonb(o: JsonObject, cx: Context) -> Jsonb` ?: The same object as a `jsonb` of its own: one copy.

**`aorta.JsonList`** A list in a `jsonb`. Nothing of it is read until it is asked for.

- `JsonList.len(l: JsonList) -> u64`: How many elements it has.
- `JsonList.at(move l: JsonList, i: u64) -> Option<Json>` ?: Element `i`, counted from 0, or `.None` behind the last.
- `JsonList.jsonb(l: JsonList, cx: Context) -> Jsonb` ?: The same list or object as a `jsonb` of its own: one copy.

**`aorta.NewObject`** An object to be. `put` takes everything that is `IntoJson`.

- `NewObject.new() -> NewObject`: An empty object.
- `NewObject.put<T: IntoJson>(mut o: NewObject, key: view str, x: T)`: Copies a key and its value. Of two with the same key, the last counts.

**`aorta.NewList`** A list to be. `push` takes everything that is `IntoJson`.

- `NewList.new() -> NewList`: An empty list.
- `NewList.push<T: IntoJson>(mut l: NewList, x: T)`: Copies a value to the end.

**`aorta.NewJson`** One value of any kind on its way to `jsonb`: `NewJson.of(5i64)`.

- `NewJson.of<T: IntoJson>(x: T) -> NewJson`: The value by itself, for a function that may give an object, a list, or anything else.

**`aorta.IntoJson`** What can be put into an object or a list: `bool`, whole numbers, `f64`, `str`, `Option` of them with null for `.None`, any part of another `jsonb`, and objects and lists. For a type of your own, build one of these, and `IntoJson.write` that. Write one value.

## Addresses

**`aorta.Inet`** SQL `inet`, as Postgres passed it. A `cidr` is stored in the same way, and SQL makes an `inet` of it by itself.

- `Inet.address(move a: Inet) -> [u8]` ?: The bytes of the address, 4 or 16 of them, where Postgres has them.
- `Inet.bits(move a: Inet) -> i32` ?: How many bits are the network's: 24 in `10.1.2.0/24`, and all of them if SQL shows no number.
- `Inet.text(move a: Inet, cx: Context) -> view str` ?: As SQL writes it.
- `Inet.from_datum(cx: Context, d: pgsys.Datum) -> Inet`: `d` must be an `inet` or a `cidr`, and last as long as `cx`.
- `Inet.datum(a: Inet) -> pgsys.Datum`: As a Datum, for the functions of `pgsys` and `pgapi`.

## Values of any type, and rows

**`aorta.Any`** A value whose type the caller of the function decided. It can be NULL.

- `oid: pgsys.Oid`
- `Any.from_datum(cx: Context, oid: pgsys.Oid, d: Option<pgsys.Datum>) -> Any`: A value from anywhere, such as a column of a query: `.None` is NULL. `d` must be of the type `oid`, and last as long as `cx`.
- `Any.is_null(a: Any) -> bool`: Whether it is NULL.
- `Any.datum(a: Any) -> Option<pgsys.Datum>`: The Datum itself, or `.None` for NULL.
- `Any.get<T: Element + Shaped + Copy>(move a: Any) -> Option<T>` ?: The value as a `T`, or `.None` for NULL: `a.get<i32>()?`, `a.get<aorta.Text>()?`. If it is of another type, that is an error.
- `Any.text(move a: Any, cx: Context) -> Option<view str>` ?: The value as SQL writes it, whatever its type is, or `.None` for NULL.
- `Any.elements(move a: Any) -> Option<[Any]>` ?: The elements of an array of any type, with their type, in the order in which they are stored: for `a: aorta.Any` that is SQL's `anyarray`. `.None` if the array itself is NULL. Any other value is an error.

**`aorta.Tuple`** A handle: a copy of it is the same row. Its values can be changed. Nothing happens to the row that it was opened from.

- `Tuple.open(cx: Context, row: pgsys.Datum) -> Tuple` ?: Opens a row. `row` must be the datum of one, and last as long as `cx`.
- `Tuple.of(cx: Context, typ: pgsys.Oid) -> Tuple` ?: A row of the type `typ` in which every column is NULL. `typ` can be a domain over a composite.
- `Tuple.columns(move t: Tuple) -> Vec<Column>` ?: Its columns, without those that were dropped.
- `Tuple.get(t: Tuple, c: Column) -> Option<pgsys.Datum>`: The value in a column, or `.None` for NULL.
- `Tuple.set(t: Tuple, c: Column, x: Option<pgsys.Datum>)`: `x` must be of the column's type.
- `Tuple.text(move t: Tuple, c: Column) -> Option<view str>` ?: The value as SQL prints it.
- `Tuple.parse(t: Tuple, c: Column, text: Option<view str>)` ?: Reads the value from text, as SQL reads a literal. The type sees NULL as well, because a domain can refuse it.
- `Tuple.datum(t: Tuple, typ: pgsys.Oid) -> pgsys.Datum` ?: The row as a value of the type `typ`: its own type, or a domain over it, which is checked.

**`aorta.Column`** One column of a row: `t.get(c)` and `t.set(c, x)` take it.

- `place: u64`
- `name: view str`
- `typ: pgsys.Oid`
- `typmod: i32`

## Settings

**`aorta.Size`** An amount of memory or disk.

- `bytes: i64`
- `Size.kb(s: Size) -> i64`: Whole kilobytes. What is left over is cut off.
- `Size.blocks(s: Size) -> i64`: Whole pages of a table or an index.
- `kb(n: i64) -> Size`: For 64 kB: `aorta.kb(64)`.
- `mb(n: i64) -> Size`: For 64 MB: `aorta.mb(64)`.
- `gb(n: i64) -> Size`: For 2 GB: `aorta.gb(2)`.
- `millis(d: std.time.Duration) -> i32` ?: A length of time as Postgres's own functions take it, such as `WaitLatch`: in milliseconds. A part of one counts as a whole, so that a short wait is not none at all. It ends at 24.8 days, and more is an error.
- `with_setting<V: IntoSetting, T>(name: view str, value: V, body: () -> T from { body } fails E) -> T` ?: Runs `body` with another value of one setting. The old value is back afterwards, also after an error or a trap.
- `with_settings<T>(changes: [(view str, view str)], body: () -> T from { body } fails E) -> T` ?: The same for several, as text: `[("work_mem", "64MB"), ("jit", "off")]`.
- `set_local<V: IntoSetting>(name: view str, value: V)` ?: Changes a setting until the end of the transaction, as `SET LOCAL` does.

**`aorta.IntoSetting`** What a setting can be set to: a `bool`, a number, a text, a `std.time.Duration`, or a `Size`.

## Queries

**`aorta.Row`** One row of what a query found, with `cx.rows` in a function that `needs { aorta.Spi }`. It is there as long as the context that the query was asked of.

- `Row.get<T: Element + Shaped + Copy>(move r: Row, n: u64) -> Option<T>` ?: The value in a column, counted from 1, or `.None` for NULL: `r.get<i64>(1)?`. If the column is of another type, that is an error. A domain is read as the type below it, and a `varchar` also as a `Text`.
- `Row.named<T: Element + Shaped + Copy>(move r: Row, name: view str) -> Option<T>` ?: The same for the first column with this name: `r.named<aorta.Text>("name")?`.
- `Row.any(move r: Row, n: u64) -> Any` ?: A column of any type, from 1, for a query that is only known when it runs.
- `Row.columns(move r: Row) -> Vec<Column>` ?: The names and types of the columns.
- `Row.tuple(move r: Row) -> Tuple` ?: The whole row, whose columns `t.get(c)` and `t.text(c)` give.

**`aorta.Prepared`** A statement to run often: `cx.prepared("select name from thing where id = $1").value((id,))?`.

- `Prepared.value<A: Arguments, T: Element + Shaped + Copy>(move p: Prepared, args: A) -> Option<T>` ?: As `cx.value`.
- `Prepared.rows<A: Arguments>(move p: Prepared, args: A) -> [Row]` ?: As `cx.rows`.
- `Prepared.run<A: Arguments>(move p: Prepared, args: A) -> u64` ?: As `cx.run`.

**`aorta.Cursor`** A query that gives its rows when they are asked for. End it with `close` or with `keep`.

- `Cursor.fetch(mut c: Cursor, n: u64) -> [Row]` ?: The next `n` rows, or fewer at the end. They are there until the next call for this cursor: `copy_to` keeps a text longer.
- `Cursor.fetch_back(mut c: Cursor, n: u64) -> [Row]` ?: The `n` rows before the place where the cursor is, the nearest first.
- `Cursor.move_by(mut c: Cursor, n: i64) -> u64` ?: Passes `n` rows, or goes back if it is less than 0, and gives how many there were.
- `Cursor.move_to(mut c: Cursor, n: u64)` ?: Goes to row `n`, counted from 1, so that `fetch` gives the one after it: 0 is before the first.
- `Cursor.close(move c: Cursor)`: Ends the query and frees its rows.
- `Cursor.keep(move c: Cursor) -> str`: Leaves the query open, and gives its name, for a function that returns a `refcursor`. Whoever gets the name closes it, with `close` in SQL or `find_cursor` here; else the end of the transaction does.

**`aorta.Outcome`** What a statement did, of which nobody knew what it is: `cx.execute`.

- `rows: [Row]`: Its rows, if it gives some.
- `count: u64`: How many rows it gave or changed.
- `code: i32`: What it was: `pgsys.SPI_OK_SELECT`, `pgsys.SPI_OK_INSERT_RETURNING`, `pgsys.SPI_OK_UTILITY` and so on.
- `Outcome.columns(move o: Outcome) -> Vec<Column>` ?: The names and types of the columns, also if there is no row. None if the statement gives no rows.

## Procedures that commit

**`aorta.Procedure`** What a procedure gets if it ends transactions. One that does not takes an `aorta.Context`, as any function.

- `Procedure.cx(p: Procedure) -> view Context`: Where to ask queries and make values, until the transaction ends: `p.cx().rows("select ..", ())?`. To keep something longer, own it: a number, `t.as_str()?.to_owned()`, a `Vec`.
- `Procedure.commit(mut p: Procedure)` ?: Commits, and begins the next transaction. If that fails, as with a deferred constraint, all since the last commit is undone, and the next transaction has begun as well. The caller decides whether this is allowed. It is not within `begin`, in a function, or in a block with `exception`: then it is the error 2D000.
- `Procedure.rollback(mut p: Procedure)` ?: Undoes all since the last commit, and begins the next transaction. It is allowed where `commit` is.
- `Procedure.commit_and_chain(mut p: Procedure)` ?: As `commit`. The next transaction has the same isolation level, and is as this one `read only` and `deferrable` or not.
- `Procedure.rollback_and_chain(mut p: Procedure)` ?: As `rollback`, with a next transaction as after `commit_and_chain`.
- `Procedure.call<A: Arguments>(mut p: Procedure, sql: view str, args: A)` ?: Runs a `call` or a `do` that may end transactions itself: `p.call("call clean($1)", (7i32,))?`. Also what must come first in a transaction: `p.call("set transaction isolation level serializable", ())?`. All else belongs to `p.cx().run`, which sees what others have committed meanwhile.
- `Procedure.cursor<A: Arguments>(p: Procedure, sql: view str, args: A) -> HeldCursor` ?: Opens a cursor that lives past a commit. One from `p.cx().cursor` does not. The first commit or rollback reads all rows that are left, and Postgres keeps them, on disk if they are many. They are as they were when the cursor was opened.
- `Procedure.ended(p: Procedure)`: The current context is again what it was before the call.

**`aorta.HeldCursor`** A cursor that lives past a commit, as a `for` loop over a query does in PL/pgSQL. End it with `close`.

- `HeldCursor.fetch(mut c: HeldCursor, p: Procedure, n: u64) -> [Row]` ?: The next `n` rows, or fewer at the end. They are there until the next `fetch`, and until the transaction ends.
- `HeldCursor.close(move c: HeldCursor)`: Ends the query and frees its rows.

## Calling functions of SQL

**`aorta.Function`** A function that is there, and which this context keeps.

- `Function.collated(move f: Function, collation: pgsys.Oid) -> Function`: The same function with another collation than the database's own.
- `Function.call<A: Arguments, R: Element + Shaped + Copy>(move f: Function, args: A) -> Option<R>` ?: Calls it. `.None` is NULL; a `STRICT` function is not called for a NULL, as in SQL. If a type is not the one that the function has, that is an error. Of a function that returns `void`, the result is an `Option<()>`. Whether the user may call it is not asked. If the name comes from the user, ask with `pgapi.Backend.object_aclcheck`.

**`aorta.Functions`** The functions that `Cache.function` has found.

## For Postgres to find this library

- `library() -> str`: What Postgres calls this library: `geo`, or `geo-1.1` if the version is in its name. For `bgw_library_name` and the like.

## What stays between calls

**`aorta.Cache`** What the function kept from its last call in this place of this query. `.None` the first time, and after a trap.

- `Cache.function(mut c: Cache<Functions>, cx: Context, name: view str) -> Function` ?: Like `Context.function`, but each name is looked up once in a query, for each place that calls your function. What a call gives lives in `cx`, as always.
- `value: Option<T>`
- `home: u64 = 0`: Where `Cache.function` keeps what it finds. Not for you.
- `Cache.get<T: std.Storable>(mut c: Cache<T>, make: () -> T fails E) -> view T` ?: The value, which `make` makes if there is none.

**`aorta.Session`** The same for the whole session, and for every function that names the same type.

- `value: Option<T>`
- `Session.get<T: std.Storable>(mut s: Session<T>, make: () -> T fails E) -> view T` ?: The value, which `make` makes if there is none.

## A type of your own

**`aorta.InOut`** A type as text. What `print` writes, `parse` must read. An error of `parse` is what the user sees for a bad literal.

- `parse(text: str) -> Self` ?: The value that a literal stands for.
- `print(x: Self) -> str`: The value as a literal.

**`aorta.Binary`** A type in the binary protocol, for drivers and `COPY ... (FORMAT binary)`. By custom, numbers are big-endian.

- `recv(bytes: [u8]) -> Self` ?: The value that these bytes stand for.
- `send(x: Self) -> Vec<u8>`: The value as bytes.

**`aorta.Parse`** The `parse` of `InOut` alone, for a struct of views: it is a trait of the struct that owns the fields, as only that can be made from text.

**`aorta.Print`** The `print` of `InOut` alone, for the struct of views.

**`aorta.Recv`** The `recv` of `Binary` alone, for the struct that owns the fields.

**`aorta.Send`** The `send` of `Binary` alone, for the struct of views.

**`aorta.Modified`** A type with a modifier, as in `vec(3)`. For a struct of views, it is a trait of the struct that owns its fields.

```blood
impl aorta.Modified for NewVec {
    fn modifier(words: [str]) -> i32 fails { aorta.Error } { ... }
    fn words(m: i32) -> str { "$m" }
    fn fit(move v: NewVec, m: i32, explicit: bool) -> NewVec fails { aorta.Error } { if v.xs.len() == m.to_u64() { v } else { fail ... } }
}
```

- `modifier(words: [str]) -> i32` ?: What `(3)` says, as a number that Postgres stores with the column: 0 or more.
- `words(m: i32) -> str`: And back, without the parentheses.
- `fit(move x: Self, m: i32, explicit: bool) -> Self` ?: The value as the modifier wants it, or an error. `explicit`: the user wrote a cast, so SQL allows that something is lost.

**`aorta.HashKey`** What `@pg.hashed` hashes. Values that are equal in SQL must have equal keys. The key must never change: hashes are stored in indexes, and decide which partition holds a row. aorta writes this for a derived `Ord` over plain fields.

**`aorta.Made`** A stored value of the type `T` that `T.builder(cx, room)?` made.

- `Made.datum<T>(move m: Made<T>) -> pgsys.Datum`: As a Datum, for the functions of `pgsys` and `pgapi`.

**`aorta.Stored`** A stored value of which the last field, a text or bytes, is read in pieces. The other fields are in `head`, where the last one is empty. Of a value that Postgres keeps outside the row, only these fields and the pieces are fetched. A struct that is searched has first what a search needs, so that a parameter `m: aorta.Stored<Store>` finds one thing in a large value fast.

- `head: T`
- `Stored.len<T>(m: Stored<T>) -> u64`: How many bytes the last field has.
- `Stored.text<T: EndsInText + Copy>(move m: Stored<T>, cx: Context, from: u64, len: u64) -> view str` ?: `len` bytes of the last field, from `from`: where they lie if they are here, else fetched into `cx`. They begin and end between two characters.
- `Stored.bytes<T: EndsInBytes + Copy>(move m: Stored<T>, cx: Context, from: u64, len: u64) -> [u8]` ?: The same for a last field of bytes.
- `compare<T: std.Ord>(a: T, b: T) -> i32`: Below, equal to or above 0. What `std.Ord` cannot order, such as NaN, comes last and equals itself, as in Postgres.
- `compare_text(a: view str, b: view str) -> i32`: By their bytes, as in the collation "C".
- `compare_lists<T: std.Ord + Copy>(a: [T], b: [T]) -> i32`: By the first element that differs. A list that ends before that is less.

## Triggers

**`aorta.TriggerResult`** What shall happen to the row. Postgres asks only before the change of a row, and instead of one.

- `Keep`: The change goes on with the row as it is.
- `Skip`: This row is not changed.
- `Replace(pgapi.OwnedHeapTuple)`

## In tests

**`aorta.testing.Server`** SQL as the test's own session runs it.

- `run(sql: str)` ?: Runs statements for what they do.
- `value(sql: str) -> str` ?: The first column of the first row, as text. "NULL" for NULL, and "" for no rows.
- `rows(sql: str) -> Vec<Vec<str>>` ?: Every row, each with its columns as text. "NULL" for NULL.
- `plan(sql: str) -> str` ?: How Postgres would run a query: what `explain (costs off)` prints, one line for each node.
- `error(sql: str) -> aorta.Error` ?: The error that a statement ends with. What the statement did is undone. No error is an error.
- `session() -> Session` ?: As the user, and in the database, of the test.

**`aorta.testing.Session`** One connection, which ends when the test does.

- `Session.run(mut s: Session, sql: str)` ?: Runs statements for what they do. Several in one text are one transaction, as from any client.
- `Session.rows(mut s: Session, sql: str) -> Vec<Vec<str>>` ?: Every row of the last statement, each with its columns as text. "NULL" for NULL.
- `Session.value(mut s: Session, sql: str) -> str` ?: The first column of the first row, as text. "NULL" for NULL, and "" for no rows.
- `Session.error(mut s: Session, sql: str) -> aorta.Error` ?: The error that a statement ends with. No error is an error. The session goes on.
- `Session.until(mut s: Session, sql: str)` ?: Asks again and again until the answer is `t`, for what others do in their own time. The end is the time that a test may take.
- `Session.start(mut s: Session, sql: str)` ?: Starts a statement and does not wait for it: it may have to wait for another session. `finish` gives its rows.
- `Session.finish(mut s: Session) -> Vec<Vec<str>>` ?: Waits for the statement that `start` sent, and gives its rows.
- `Session.notifications(mut s: Session) -> Vec<Notification>` ?: What `LISTEN` has brought since the last time. A session is told when it has done a statement, so this does an empty one.
- `Session.notices(mut s: Session) -> Vec<aorta.Error>`: The messages that the server has sent since the last time: notices, warnings and what else `client_min_messages` lets through.

**`aorta.testing.Notification`** What a `NOTIFY` said.

- `channel: str`
- `payload: str`

**`aorta.testing.Bench`** What a `@pg.bench` function measures with. What is between two calls of `next` is timed, and what is before the loop is not:

```blood
@pg.bench pub fn greets(cx: aorta.Context, mut b: aorta.testing.Bench) needs { aorta.Mem } fails { aorta.Error } {
    while b.next() { b.keep(greet("you").len()) }
}
```

- `left: u64`
- `from: u64 = 0`
- `ns: Option<u64> = .None`
- `Bench.of(rounds: i64) -> Bench`: For the code that aorta writes.
- `Bench.next(mut b: Bench) -> bool`: True as often as the round has to run. `aorta bench` decides how often that is.
- `Bench.keep(b: Bench, n: u64)`: Uses a number that came out of the work. Work whose result nobody uses is left out of a release.
- `Bench.took(b: Bench) -> i64` ?: For the code that aorta writes: how long it all took. A function that leaves the loop early has not measured anything.

## Annotations

What each goes on, and what can be in its parentheses. `cost=number` is written `cost: 10`, and a kind alone, such as `text`, is a value without a name. The pages say what they mean.

| | On | Takes |
|---|---|---|
| `@pg.only` | any | `min=int`, `max=int` |
| `@pg.fn` | function | `name=text`, `schema=text`, `immutable`, `stable`, `volatile`, `strict`, `parallel_safe`, `parallel_restricted`, `parallel_unsafe`, `leakproof`, `window`, `cost=number`, `rows=number`, `security_definer`, `search_path=text`, `support=name`, `returns=text`, `returns_table=text`, `procedure`, `requires=list`, `sql=text/bool` |
| `@pg.operator` | function | `name=text`, `commutator=text`, `negator=text`, `restrict=text`, `join=text`, `hashes`, `merges` |
| `@pg.cast` | function, struct, enum, type | `implicit`, `assignment`, `explicit`, `inout`, `binary`, `from=name`, `to=name` |
| `@pg.trigger` | function | `name=text`, `schema=text` |
| `@pg.event_trigger` | function | `name=text`, `schema=text` |
| `@pg.test` | function | `sqlstate=text`, `error=text`, `leaks=text`, `conf=text`, `isolated` |
| `@pg.bench` | function |  |
| `@pg.arg` | parameter | `name=text`, `default=text`, `type=text`, `variadic` |
| `@pg.type` | struct | `name=text`, `schema=text`, `align=text`, `storage=text`, `category=text`, `preferred`, `delimiter=text`, `analyze=name`, `subscript=name`, `owned=name`, `requires=list` |
| `@pg.enum` | enum | `name=text`, `schema=text`, `requires=list` |
| `@pg.composite` | struct | `name=text`, `schema=text`, `requires=list` |
| `@pg.domain` | type | `name=text`, `schema=text`, `check=text`, `not_null`, `requires=list` |
| `@pg.ordered` | struct |  |
| `@pg.hashed` | struct |  |
| `@pg.aggregate` | struct | `name=text`, `schema=text`, `space=int`, `hypothetical`, `sort_operator=text`, `immutable`, `stable`, `volatile`, `parallel_safe`, `parallel_restricted`, `parallel_unsafe`, `requires=list` |
| `@pg.series` | struct | `name=text`, `schema=text`, `immutable`, `stable`, `volatile`, `parallel_safe`, `parallel_restricted`, `parallel_unsafe`, `cost=number`, `rows=number`, `returns_table=text`, `requires=list` |
| `@pg.label` | variant | `text`, `also=list` |
| `@pg.other` | variant |  |
| `@pg.sql` | alone | `text`, `name=text`, `requires=list`, `creates=list`, `position=text` |
| `@pg.sql_file` | alone | `text`, `name=text`, `requires=list`, `creates=list`, `position=text` |
| `@pg.schema` | namespace | `text`, `external=bool` |
| `@pg.defaults` | namespace | `immutable`, `stable`, `volatile`, `parallel_safe`, `parallel_restricted`, `parallel_unsafe` |
| `@pg.init` | function |  |
| `@pg.export` | function | `name=text`, `type=text` |
| `@pg.settings` | service | `prefix=text` |
| `@pg.guc` | operation | `default=any`, `min=number/text`, `max=number/text`, `off=int`, `unit=name`, `fraction`, `check=name`, `name=text`, `userset`, `suset`, `sighup`, `backend`, `su_backend`, `postmaster`, `explain`, `report`, `superuser_only`, `no_show_all`, `disallow_in_file` |
| `@pg.hook` | function | `emit_log, before`, and no other: all other hooks are [services of `pgapi`](callbacks.md) |
| `@pg.callback` | function | `type: "MemoryContextCallbackFunction"`, and no other: all other callbacks are [services of `pgapi`](callbacks.md) |
| `@pg.callback_addresses` | service |  |
