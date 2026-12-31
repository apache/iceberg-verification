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

# Binary single-value serialization

Appendix D of the Iceberg table spec defines how a single value of a known type
is serialized to binary. Expected values come from its binary table and the
Appendix B uuid example, never from an implementation's output.

## Assertion

```
decode(type, bytes) == value
encode(type, value) == bytes
```

For `boolean`, the spec pins `encode(type, true)` only to a non-zero byte. A
case with a non-zero byte asserts decoding and that encoding `true` produces
exactly one non-zero byte, without comparing the bytes. The `00` case asserts
both directions exactly. Every other case asserts both directions.

## Scope

`binary/` is independently subscribable and covers the serialization behind
manifest lower and upper bounds: every supported primitive, at the boundaries
the scheme fixes. These include little-endian ints and longs, IEEE 754 floats
and doubles, epoch-relative dates, times and timestamps, UTF-8 strings, the
big-endian uuid of Appendix B, raw `fixed` and `binary` bytes, and decimal as a
minimal two's-complement big-endian unscaled value.

## Case format

`binary/cases.json` holds a `cases` array. Each case has this shape:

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

`id` is unique within this surface. `input.type` is a type string and
`input.bytes` is uppercase hex. `decoded.value` is the language-neutral value
both directions must produce. `clause` records the Appendix D table row;
`spec_ref` links to the clause at an apache/iceberg commit.

## Language-neutral values

- `long`, `time`, and all four timestamp types are decimal or ISO strings so
  JSON number handling cannot lose 64-bit precision. `int` values are JSON
  numbers.
- Decimal values are scale-preserving strings (`"14.20"`).
- Dates use ISO `YYYY-MM-DD`. Times and timestamps without a zone use ISO
  local forms. Zoned timestamps end in `Z`.
- `fixed` and `binary` values are uppercase hexadecimal strings with two
  digits per byte and no separators. UUID values use canonical lowercase
  hyphenated text.
- `float` and `double` values use decimal representations of their binary64
  values. Binary32 values are represented exactly as binary64 numbers, including
  subnormals, rather than using the shortest binary32 round-trip decimal.

## Procedure and comparison

For each case in `binary/`, parse `input.type`, then decode `input.bytes` per
the Appendix D binary table. Normalize only the transport encodings above and
compare with `decoded.value`, by value for temporal types. Encode
`decoded.value` and compare with `input.bytes`; for a `true` boolean, check
instead that the encoding is exactly one non-zero byte.

Compare a date, time or timestamp as a value at its type's declared precision,
not as formatted text: days since the Unix epoch for `date`; microseconds
since midnight for `time`; microseconds for `timestamp` and `timestamptz`;
nanoseconds for `timestamp_ns` and `timestamptz_ns`. Zoned types apply their
zone before counting. Fraction widths are not part of the comparison.

Report every difference. Label a decode failure `binary/<case-id> decode` and
an encode mismatch `binary/<case-id> encode`. A runner reports `pass`, `fail`,
or `skip`; `skip` means the subdirectory or type is unsupported and was not
run.

## Provenance

The Appendix D binary table and Appendix B uuid example define the expected
values, pinned to apache/iceberg commit `8224af8c6628099564f01240072cf823d5f4a9b5`.
Run `make validate` to recompute the bytes from each decoded value using Python's
standard library. The validator reads fixtures without changing them and fails
on a difference. The existing cases were cross-checked against PyIceberg 0.12.0
(`pyiceberg.conversions` `to_bytes` and `from_bytes`); the implementation is a
cross-check, not the source of truth.

## Left out on purpose

- NaN, positive and negative infinity, and -0.0. The binary table fixes no bit
  patterns for them; waiting on the open dev-list question tracked as
  iceberg-verification#43.
- `geometry` and `geography` (WKB belongs to Appendix G), `variant`, and
  `unknown`.
- `struct`, `list` and `map`: the binary table marks them not supported.
- Decimal zero: "the minimum number of bytes" does not settle whether zero
  is one `00` byte or zero bytes.
- The specific non-zero byte a `true` boolean encodes to: the spec pins only a
  single non-zero byte.
- Year-1 and year-9999 edges for `timestamp_ns` and `timestamptz_ns`: those
  instants do not fit an 8-byte long. The nanosecond edge cases use the exact
  bounds of an 8-byte long instead.
