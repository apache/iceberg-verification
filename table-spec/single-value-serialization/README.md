<!--
  ~ Licensed to the Apache Software Foundation (ASF) under one
  ~ or more contributor license agreements.  See the NOTICE file
  ~ distributed with this work for additional information
  ~ regarding copyright ownership.  The ASF licenses this file
  ~ to you under the Apache License, Version 2.0 (the
  ~ "License"); you may not use this file except in compliance
  ~ with the License.  You may obtain a copy of the License at
  ~
  ~   http://www.apache.org/licenses/LICENSE-2.0
  ~
  ~ Unless required by applicable law or agreed to in writing,
  ~ software distributed under the License is distributed on an
  ~ "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
  ~ KIND, either express or implied.  See the License for the
  ~ specific language governing permissions and limitations
  ~ under the License.
  -->

# Single-value serialization

Appendix D of the Iceberg table spec defines how a single value of a known type
is serialized to binary and to JSON. The Iceberg specification is the source of
truth for this surface. Expected values come from the Appendix D tables and the
Appendix B uuid example, never from an implementation's output.

## Assertion

The two subdirectories assert different expressions and are subscribed to
independently.

`binary/`:

```
decode(type, bytes) == value
encode(type, value) == bytes
```

with one exception: `boolean` reads any non-zero byte as true, and the spec
pins `encode(type, true)` only to "non-zero byte", not to one byte value. A
boolean case with a non-zero byte asserts the decode direction and that
`encode(type, true)` is exactly one non-zero byte, without comparing the bytes;
the `00` case asserts both directions exactly. Every other case asserts both
directions.

`json/`:

```
valid: true   decode(type, parse(json)) == value
valid: false  decode(type, parse(json)) must fail
```

Bytes are not compared for `json/`; the input is the JSON text itself, held as
a string, and the decoded value is the language-neutral form below.

## Scope

- `binary/` - the canonical serialization behind manifest lower and upper
  bounds: every primitive the binary table supports, at the boundaries the
  scheme fixes. Little-endian ints and longs, IEEE 754 floats and doubles,
  epoch-relative dates, times and timestamps, UTF-8 strings, the big-endian
  uuid of Appendix B, raw `fixed` and `binary` bytes, and decimal as a minimal
  two's-complement big-endian unscaled value.
- `json/` - the JSON serialization used for constant default values: every
  primitive at the table's examples and edges, plus one case each for `struct`
  (keyed by field ID), `list` and `map`, and the rejections the table states
  as `must`.

## Case format

Each `cases.json` holds a `cases` array. A `binary/` case has this shape:

```json
{
  "id": "int-min",
  "valid": true,
  "input": { "type": "int", "bytes": "00000080" },
  "decoded": { "value": -2147483648 },
  "clause": "Binary single-value serialization, int: Stored as 4-byte little-endian",
  "spec_ref": "https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#binary-single-value-serialization"
}
```

A `json/` case replaces `input.bytes` with `input.json`, the JSON text as a
string, and drops `decoded` when `valid` is `false`:

```json
{
  "id": "json-list-of-long",
  "valid": true,
  "input": {
    "type": { "type": "list", "element-id": 2, "element-required": true, "element": "long" },
    "json": "[1, 2]"
  },
  "decoded": { "value": ["1", "2"] },
  "clause": "JSON single-value serialization, list: Stores a JSON array of values that are serialized using this JSON single-value format",
  "spec_ref": "https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/spec.md#json-single-value-serialization"
}
```

| field | meaning |
| --- | --- |
| `id` | case id, unique within this surface |
| `valid` | `true` unless the case asserts a rejection; `valid: false` appears only in `json/` |
| `input.type` | the type string, or an Appendix C type JSON object for `struct`, `list`, `map` |
| `input.bytes` | the binary serialization as uppercase hex (`binary/` only) |
| `input.json` | the JSON text a conformant serializer writes (`json/` only) |
| `decoded.value` | the language-neutral value both directions must produce |
| `clause` | the Appendix D table row the case pins |
| `spec_ref` | link to the clause in `format/spec.md` at an apache/iceberg commit |

## Language-neutral values

- `long`, `time`, and all four timestamp types are decimal or ISO strings so
  JSON number handling cannot lose 64-bit precision. `int` values are JSON
  numbers.
- Decimal values are scale-preserving strings (`"14.20"`), including the
  negative-scale case, whose string is the scientific form the JSON table
  requires (`"2E+20"`).
- Dates use ISO `YYYY-MM-DD`. Times and timestamps without a zone use ISO
  local forms. Zoned timestamps end in `Z` in both directories: `json/` input
  keeps the `+00:00` offset the table requires, and its decoded value replaces
  that offset with `Z`.
- `fixed` and `binary` values are uppercase hexadecimal strings with two
  digits per byte and no separators. In `json/` the `input.json` text follows
  the spec's table, whose hexadecimal example is lowercase; the decoded value
  is normalized to uppercase before comparison.
- UUID values use canonical lowercase hyphenated text.
- Struct values are objects keyed by field ID, list values are arrays, and map
  values are objects with `keys` and `values` arrays, each element encoded by
  its own type's rule.
- `float` and `double` values are written as the shortest decimal that
  round-trips to the same IEEE 754 value, including subnormals; every shipped
  value is exact.

## Procedure and comparison

For each case in a subscribed subdirectory:

1. Parse `input.type` (a type string, or Appendix C type JSON for the nested
   forms in `json/`). A `decimal(P, S)` type with negative `S` is not a
   parseable type string: take the precision and signed scale from it and build
   the decimal type directly. Count a rejection only once the value parser has
   run; if the case cannot reach the value parser, report it as unsupported.
2. In `binary/`, decode `input.bytes` per the Appendix D binary table and
   normalize only the transport encodings documented above; compare with
   `decoded.value`, by value for `date`, `time` and the timestamp types (see
   below). Then encode `decoded.value` the same way and compare with
   `input.bytes`. For a `true` boolean, check instead that the encoding is
   exactly one non-zero byte.
3. In `json/`, parse `input.json` as JSON. For `valid: true`, decode per the
   Appendix D JSON table and compare with `decoded.value`, by value for the
   temporal types. Compare each map as the entries formed by zipping `keys[i]`
   with `values[i]`: entry order is not significant, but keys and values must
   not be sorted independently. For `valid: false`, decoding must fail; a
   successful decode is a failure.

A `date`, `time` or timestamp value is compared as a value at the type's
declared precision, never as formatted text. Parse the decoded string and the
other side to the same unit: days since the Unix epoch for `date`;
microseconds since midnight for `time`; microseconds for `timestamp` and
`timestamptz`; nanoseconds for `timestamp_ns` and `timestamptz_ns`. Zoned types
apply their zone before counting. A formatter that writes a zero fraction as
no fraction, or as `.000000` or `.000000000`, is correct for its type, so the
fixtures' fraction widths are not part of the comparison.

Report every difference. A decode failure is labeled
`<subdirectory>/<case-id> decode`; an encode mismatch is labeled
`<subdirectory>/<case-id> encode`. A runner reports `pass`, `fail`, or `skip`;
`skip` means the subdirectory or type is unsupported and was not run.

## Provenance

The Binary single-value serialization and JSON single-value serialization
tables of Appendix D, and the Appendix B uuid example, define the expected
values, pinned to apache/iceberg commit `8224af8c6628099564f01240072cf823d5f4a9b5`.
Run `make validate` to recompute every `binary/` case's bytes from its decoded
value using only Python's standard library, and to re-parse every `json/` case
and check its normalized form and the `must` clauses. The validator reads
fixtures without changing them and fails on a difference, labeling the case.
The `binary/` cases were cross-checked against PyIceberg 0.12.0
(`pyiceberg.conversions` `to_bytes` and `from_bytes`), and the `json/` cases
were cross-checked against Apache Iceberg Java 1.10.0
`SingleValueParser.fromJson`. Implementations are cross-checks, not the
source of truth.

## Left out on purpose

- NaN, positive and negative infinity, and -0.0, in both subdirectories. The
  binary table fixes no bit patterns for them and JSON cannot carry them;
  waiting on the open dev-list question tracked as iceberg-verification#43.
- `geometry` and `geography` (WKB belongs to Appendix G, and WKT string
  comparison is unsettled), `variant`, and `unknown` (the binary table marks
  it not supported).
- `struct`, `list` and `map` in `binary/`: the binary table marks them not
  supported, so there is nothing to assert. The `json/` cases cover them.
- Decimal zero in `binary/`: "the minimum number of bytes" does not settle
  whether zero is one `00` byte or zero bytes.
- The specific non-zero byte a `true` boolean encodes to: the spec pins only a
  single non-zero byte, so the fixtures check its length and value, not the
  byte itself.
- A `Z` suffix in `timestamptz` and `timestamptz_ns` JSON: the table says the
  offset "must be '+00:00'", and whether ISO `Z` is acceptable is not settled.
  The validator fails a `valid: true` case that uses `Z`, and it does not
  accept a `valid: false` case that uses `Z` as a must-backed rejection.
- JSON rejections the table does not state as `must`, such as a decimal string
  whose digit count does not match a positive scale.
- The negative-scale type string `decimal(1, -20)` is not a form the type
  grammar defines; the case's `input.type` is a service notation for the JSON
  value, not a parseable type string.
- Year-1 and year-9999 edges for `timestamp_ns` and `timestamptz_ns`: those
  instants do not fit an 8-byte long, so the scheme cannot carry them. The
  nanosecond edge cases use the exact bounds of an 8-byte long instead.
