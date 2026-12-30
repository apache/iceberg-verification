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

# UUID ordering

Comparing two `uuid` values should give the same answer in every
implementation. The order also decides the lower and upper bounds written for a
`uuid` column, and the files a filter on those bounds can skip.

## Assertion

```
sign(compare(a, b)) == expected
```

For a case with a set of values, the assertion is the minimum and maximum of
the set under the same `compare`.

## Status

The specification does not define the order of `uuid` values.
[Sorting](https://github.com/apache/iceberg/blob/a51e57f996cf1d8a22562fc60288cbb4da942fbd/format/spec.md#sorting)
says nothing about it, and
[Appendix D](https://github.com/apache/iceberg/blob/a51e57f996cf1d8a22562fc60288cbb4da942fbd/format/spec.md#binary-single-value-serialization)
fixes only the bytes, a "16-byte big-endian value". Comparing those bytes as
unsigned values and comparing them as two signed 64-bit integers give different
answers. The question is open on dev@:
https://lists.apache.org/thread/h98g6sxm6mj2vcqmj3rf6vxsrx01gnb8

Until the thread settles, this surface holds inputs only, in `inputs.json`.
There are no expected values, and `make validate` does not read the file. Once
the order is decided, `inputs.json` becomes `cases.json`, and each case gains
`valid: true` and a `decoded` value with the expected sign, or the expected
minimum and maximum.

## Inputs

The pairs are written by hand so that unsigned byte order and signed 64-bit
order disagree:

- `first-byte-00-vs-ff` and `first-byte-80-vs-7f`: the first byte on either
  side of `0x80`.
- `byte-8-7f-vs-80`: equal first 8 bytes, with byte 8, the first byte of the
  fourth group, on either side of `0x80`. Byte 8 starts the second 64-bit half.
- `nil-vs-max`: the nil uuid against the max uuid.
- `bounds-straddle-80`: a set of values on both sides of `0x80`, as a column's
  lower and upper bounds would be derived from it.

Two cases are controls that give the same answer under either order:

- `value-vs-itself`: a value compared with itself.
- `last-byte-only`: two values that differ only in the last byte, `0x7f`
  against `0x80`, so comparing single bytes as signed reverses it.

## Case format

`inputs.json` holds a `cases` array. A case has this shape:

```json
{
  "id": "first-byte-80-vs-7f",
  "input": {
    "a": "80000000-0000-0000-0000-000000000000",
    "b": "7fffffff-ffff-ffff-ffff-ffffffffffff"
  },
  "clause": "16-byte big-endian value, see example in Appendix B",
  "spec_ref": "https://github.com/apache/iceberg/blob/a51e57f996cf1d8a22562fc60288cbb4da942fbd/format/spec.md#binary-single-value-serialization"
}
```

| field | meaning |
| --- | --- |
| `id` | case id, unique within this surface |
| `input.a`, `input.b` | the two values to compare, for a pair case |
| `input.values` | the values to reduce to a minimum and maximum, for a set case |
| `clause` | the specification text the case rests on |
| `spec_ref` | link to the clause in `format/spec.md` at an apache/iceberg commit |

UUID values use canonical lowercase hyphenated text.

## Consumer loop

For each case:

1. Parse each uuid with the implementation's uuid type.
2. For a pair case, compare `a` with `b` using the implementation's logical
   Iceberg `uuid` comparator, the one it uses for sort order and for evaluating
   column bounds, and report the sign: `-1`, `0` or `1`. A file format's
   statistics comparator, such as Parquet's, is not the one under test.
3. For a set case, report the minimum and maximum of `input.values` under the
   same comparator.

Until expected values exist, a runner can report its answers but cannot pass or
fail a case.

## Left out on purpose

- Expected values, until dev@ decides the order.
- How readers handle bounds already written in signed order. That is reader
  behavior, not a fixed result.
- Sort order and clustering guarantees.
- A reference table with `uuid` file bounds that straddle `0x80`, for
  filtered scans. Whether that belongs here is an open question on
  [#56](https://github.com/apache/iceberg-verification/issues/56).
