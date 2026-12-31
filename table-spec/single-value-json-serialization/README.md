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

# JSON single-value serialization

Appendix D of the Iceberg table spec defines how a single value of a known type
is serialized to JSON. Expected values come from its JSON table, never from an
implementation's output.

## Assertion

```
valid: true   decode(type, parse(json)) == value
valid: false  decode(type, parse(json)) must fail
```

Bytes are not compared; the input is JSON text held as a string, and the
decoded value is the language-neutral form below.

## Scope

`json/` is independently subscribable and covers the JSON serialization used
for constant default values: every primitive at the table's examples and edges,
plus one case each for `struct` (keyed by field ID), `list` and `map`, and the
rejections the table states as `must`.

## Case format

`json/cases.json` holds a `cases` array. `input.json` is JSON text as a string;
a `valid: false` case omits `decoded`.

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

`id` is unique within this surface. `input.type` is a type string, or an
Appendix C type JSON object for `struct`, `list` or `map`. `decoded.value` is
the language-neutral result. `clause` records the Appendix D table row;
`spec_ref` links to the clause at an apache/iceberg commit.

## Language-neutral values

- `long`, `time`, and all four timestamp types are decimal or ISO strings so
  JSON number handling cannot lose 64-bit precision. `int` values are JSON
  numbers.
- Decimal values are scale-preserving strings (`"14.20"`), including the
  negative-scale case (`"2E+20"`).
- Dates use ISO `YYYY-MM-DD`. Times and timestamps without a zone use ISO
  local forms. Zoned input timestamps use the `+00:00` offset the table
  requires; decoded values replace that offset with `Z`.
- `fixed` and `binary` values are uppercase hexadecimal strings with two
  digits per byte and no separators. `input.json` follows the spec's table,
  whose hexadecimal example is lowercase; normalize decoded values to
  uppercase before comparison. UUID values use canonical lowercase hyphenated
  text.
- Struct values are objects keyed by field ID, list values are arrays, and map
  values are objects with `keys` and `values` arrays, each element encoded by
  its own type's rule.
- `float` and `double` decoded values use decimal representations of their
  binary64 values. Binary32 values are represented exactly as binary64 numbers,
  including subnormals, rather than using the shortest binary32 round-trip
  decimal.

## Procedure and comparison

For each case in `json/`, parse `input.type` (a type string, or Appendix C type
JSON for nested forms). A `decimal(P, S)` type with negative `S` is not a
parseable type string: take the precision and signed scale from it and build
the decimal type directly. Count a rejection only once the value parser has
run; if the case cannot reach the value parser, report it as unsupported.

Parse `input.json` as JSON. For `valid: true`, decode per the Appendix D JSON
table and compare with `decoded.value`, by value for temporal types. Compare
each map as the entries formed by zipping `keys[i]` with `values[i]`: entry
order is not significant, but keys and values must not be sorted independently.
For `valid: false`, decoding must fail; a successful decode is a failure.

Compare a date, time or timestamp as a value at its type's declared precision,
not as formatted text: days since the Unix epoch for `date`; microseconds
since midnight for `time`; microseconds for `timestamp` and `timestamptz`;
nanoseconds for `timestamp_ns` and `timestamptz_ns`. Zoned types apply their
zone before counting. Fraction widths are not part of the comparison.

Report every difference. Label a decode failure `json/<case-id> decode`. A
runner reports `pass`, `fail`, or `skip`; `skip` means the subdirectory or type
is unsupported and was not run.

## Provenance

The Appendix D JSON table defines the expected values, pinned to apache/iceberg
commit `8224af8c6628099564f01240072cf823d5f4a9b5`. Run `make validate` to
re-parse each case and check its normalized form and the `must` clauses. The
validator reads fixtures without changing them and fails on a difference. The
existing cases were cross-checked against Apache Iceberg Java 1.10.0
`SingleValueParser.fromJson`; the implementation is a cross-check, not the
source of truth.

## Left out on purpose

- NaN, positive and negative infinity, and -0.0; waiting on the open dev-list
  question tracked as iceberg-verification#43.
- `geometry` and `geography` (WKT string comparison is unsettled), `variant`,
  and `unknown`.
- A `Z` suffix in `timestamptz` and `timestamptz_ns`: the table says the
  offset "must be '+00:00'", and whether ISO `Z` is acceptable is not settled.
  The validator rejects both `valid: true` and `valid: false` cases using `Z`.
- Rejections the table does not state as `must`, such as a decimal string whose
  digit count does not match a positive scale or exceeds declared precision.
  Appendix D does not state whether an over-precision decimal must be rejected.
- The negative-scale type string `decimal(1, -20)` is not a form the type
  grammar defines; the case's `input.type` is a service notation for the JSON
  value, not a parseable type string.
- Year-1 and year-9999 edges for `timestamp_ns` and `timestamptz_ns`: those
  instants do not fit an 8-byte long. The nanosecond edge cases use the exact
  bounds of an 8-byte long instead.
