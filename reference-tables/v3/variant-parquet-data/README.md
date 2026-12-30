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
is written in the tagged form described under
[Variant values](../../README.md#variant-values).

## Scope

Variant: one append of one data file with a `variant` column. The rows hold an
object with a nested object, an array of mixed elements that include a variant
null and an object, a string and an `int32` at the root, a variant null at the
root, a SQL null, an empty object and an empty array, an object whose field
names include one with a dot and one whose value is a variant null, and an
object holding every primitive that JSON cannot represent: `int8`, `int16`,
`int64`, `float`, `double`, the three decimal widths, `date`, `time`, the four
timestamps, `binary` and `uuid`.

A variant null at the root and a SQL null are different values, and the spec
counts only the second as null in `null_value_counts`, so both appear. The
variant encoding sorts an object's field names but fixes no order for its
values, and calls an object an unordered collection, so `expected/scan.json`
lists each object's fields sorted by name only as a convention; see
[Comparing variant values](../../README.md#comparing-variant-values).

The same object holds a negative decimal, and a date and a timestamp before
1970, which a reader must sign-extend correctly.

The table leaves out strings of 64 bytes or more, objects and arrays with more
than 255 elements, and offsets and field IDs wider than one byte. They need more
or larger values, and are left to a later table.

The data file is unshredded: the column is a Parquet group of `metadata` and
`value`, with no `typed_value`. Shredding is a writer's choice of physical
encoding, and reading a shredded file needs its own table.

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
              "tstz_ns": {"timestamptz_ns": "2024-02-29T12:30:45.123456789+00:00"},
              "ts_ns": {"timestamp_ns": "2024-02-29T12:30:45.123456789"},
              "bin": {"binary": "DEADBEEF"},
              "uuid": {"uuid": "f79c3e09-677c-4bbd-a479-3f349cb785e7"},
              "date_1969": {"date": "1969-07-20"},
              "dec4_neg": {"decimal4": "-12.34"},
              "ts_1969": {"timestamp": "1969-07-20T20:17:40.000001"}
            }
          }
        }
      ]
    }
  ]
}
```
