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

# v3/variant-parquet-data

Input to `reference-tables/GenerateTables.java`. The schema and partition spec are
the spec's JSON forms. The single commit appends one data file holding its rows,
written in the spec's single-value JSON keyed by field ID, with `long` values as
strings. The spec defines no single-value JSON for `variant`, so a variant value
is written in the tagged form described under [Variant values](#variant-values).

## Scope

Variant: one append of one data file whose `variant` column covers each shape a
reader decodes. The rows hold an object with a nested object, an array of mixed
elements that include a variant null and an object, a string and an `int32` at the
root, a variant null at the root, a SQL null, an empty object and an empty array,
an object whose field names include one with a dot and one whose value is a
variant null, and an object holding every primitive that JSON cannot represent:
`int8`, `int16`, `int64`, `float`, `double`, the three decimal widths, `date`,
`time`, the four timestamps, `binary` and `uuid`.

A variant null at the root and a SQL null are different values, and the spec
counts only the second as null in `null_value_counts`, so both appear. The
variant encoding sorts an object's field names but fixes no order for its
values, and calls an object an unordered collection, so `expected/scan.json`
lists each object's fields sorted by name only as a convention; see
[Comparing variant values](#comparing-variant-values).

The data file is unshredded: the column is a Parquet group of `metadata` and
`value`, with no `typed_value`. Shredding is a writer's choice of physical
encoding, and reading a shredded file needs its own table.

## Variant values

Every variant node is a JSON object with a single key that names its type. The
keys are this table's own names. They follow Iceberg's type names, so
`timestamp` is the variant encoding's timestamp without time zone and
`timestamptz` its timestamp with time zone, the reverse of the encoding's own
"timestamp" for type ID 12. The table maps each key to the
[variant encoding](https://github.com/apache/parquet-format/blob/master/VariantEncoding.md#encoding-types)
basic type and primitive type ID it stands for:

| Key | Encoding | Value |
| --- | --- | --- |
| `null` | primitive 0 | `null` |
| `boolean` | primitive 1 (true), 2 (false) | `true` or `false` |
| `int8`, `int16`, `int32` | primitive 3, 4, 5 | JSON number in the type's range |
| `int64` | primitive 6 | string, following the 64-bit integer rule in `CONTRIBUTING.md` |
| `double` | primitive 7 | JSON number |
| `decimal4`, `decimal8`, `decimal16` | primitive 8, 9, 10 | string with no exponent; the scale is the number of digits after the point, and the precision falls in the width's band (1 to 9, 10 to 18, 19 to 38) |
| `date` | primitive 11 | ISO-8601 date |
| `timestamptz` | primitive 12 | ISO-8601 with offset `+00:00` and six fractional digits |
| `timestamp` | primitive 13 | ISO-8601 without offset and with six fractional digits |
| `float` | primitive 14 | JSON number |
| `binary` | primitive 15 | uppercase hexadecimal, following `CONTRIBUTING.md` |
| `string` | basic type 1 (short string) or primitive 16 | JSON string |
| `time` | primitive 17 | ISO-8601 time with six fractional digits |
| `timestamptz_nanos` | primitive 18 | ISO-8601 with offset `+00:00` and nine fractional digits |
| `timestamp_nanos` | primitive 19 | ISO-8601 without offset and with nine fractional digits |
| `uuid` | primitive 20 | lowercase hyphenated UUID string |
| `object` | basic type 2 | JSON object from field name to variant node |
| `array` | basic type 3 | JSON array of variant nodes |

A SQL null is a JSON `null` in place of the node, as for any other column.

## Comparing variant values

A variant value is compared node by node. Two nodes are equal when their keys
are equal and their values are equal. The key is compared exactly, so `int8` 1
and `int32` 1 differ, although the encoding places them in one equivalence
class: the assertion is that a reader returns what the file holds. Array
elements keep their order. An object's fields are compared as a set of name and
node pairs, because the encoding fixes no order for them.

## Input

```json
{
  "format-version": 3,
  "description": "A long id and an optional variant. One append of ten rows: nested object, mixed array, root string and int32, root variant null, SQL null, empty object and array, object with a dotted name and a null field, and every non-JSON primitive. Unshredded.",
  "schema": {
    "type": "struct",
    "schema-id": 0,
    "fields": [
      {
        "id": 1,
        "name": "id",
        "required": true,
        "type": "long"
      },
      {
        "id": 2,
        "name": "v",
        "required": false,
        "type": "variant"
      }
    ]
  },
  "partition-spec": {
    "spec-id": 0,
    "fields": []
  },
  "commits": [
    {
      "data-file": "a",
      "rows": [
        {
          "1": "1",
          "2": {
            "object": {
              "event": {"string": "click"},
              "user": {"object": {"name": {"string": "alpha"}, "id": {"int64": "42"}}}
            }
          }
        },
        {
          "1": "2",
          "2": {
            "array": [
              {"int8": 1},
              {"string": "two"},
              {"null": null},
              {"boolean": true},
              {"object": {"k": {"int32": 3}}}
            ]
          }
        },
        {"1": "3", "2": {"string": "plain"}},
        {"1": "4", "2": {"int32": 7}},
        {"1": "5", "2": {"null": null}},
        {"1": "6", "2": null},
        {"1": "7", "2": {"object": {}}},
        {"1": "8", "2": {"array": []}},
        {
          "1": "9",
          "2": {
            "object": {
              "user.name": {"string": "dotted"},
              "gone": {"null": null},
              "flag": {"boolean": false}
            }
          }
        },
        {
          "1": "10",
          "2": {
            "object": {
              "i8": {"int8": -128},
              "i16": {"int16": 300},
              "i64": {"int64": "9007199254740993"},
              "f": {"float": 1.5},
              "d": {"double": 2.25},
              "dec4": {"decimal4": "12.34"},
              "dec8": {"decimal8": "1234567890.12"},
              "dec16": {"decimal16": "12345678901234567890.123"},
              "date": {"date": "2024-02-29"},
              "time": {"time": "12:30:45.123456"},
              "tstz": {"timestamptz": "2024-02-29T12:30:45.123456+00:00"},
              "ts": {"timestamp": "2024-02-29T12:30:45.123456"},
              "tstz_ns": {"timestamptz_nanos": "2024-02-29T12:30:45.123456789+00:00"},
              "ts_ns": {"timestamp_nanos": "2024-02-29T12:30:45.123456789"},
              "bin": {"binary": "DEADBEEF"},
              "uuid": {"uuid": "f79c3e09-677c-4bbd-a479-3f349cb785e7"}
            }
          }
        }
      ]
    }
  ]
}
```
