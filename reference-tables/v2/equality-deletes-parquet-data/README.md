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

# v2/equality-deletes-parquet-data

Input to `reference-tables/GenerateTables.java`. The schema and partition spec are
the spec's JSON forms. The first commit appends one data file holding its rows,
written in the spec's single-value JSON keyed by field ID, with `long` values as
strings. Each later commit adds one Parquet equality delete file, named by
`file`, matching on the field IDs in `equality-ids`, and holding the listed rows
in the same JSON form, with exactly those field IDs. The last commit also adds a
data file in the same row delta.

## Scope

Equality delete files: their `equality_ids`, null values in a delete column, and
the spec's scope rule for applying them:

> An _equality_ delete file must be applied to a data file when all of the
> following are true:
>
> - The data file's data sequence number is _strictly less than_ the delete's
>   data sequence number
> - The data file's partition (both spec id and partition values) is equal [4]
>   to the delete file's partition _or_ the delete file's partition spec is
>   unpartitioned

`ed1` matches on `data` (ID 2) and holds `"bravo"` and null. The spec says "A
`null` value in a delete column matches a row if the row's value is `null`,
equivalent to `col IS NULL`", so `ed1` deletes ids 2 and 4. A reader that
compares with SQL `=` keeps id 4.

The last commit is an upsert: in one row delta it adds `b`, holding a new row
for id 3, and `ed2`, which matches on `id` (ID 1) and holds 3. `b` and `ed2`
share a data sequence number, so `ed2` deletes id 3 from `a` only. A reader that
compares sequence numbers with less-than-or-equal also deletes `b`'s row. `b`'s
row has `data` `"bravo"`, so a reader that ignores sequence numbers altogether
also deletes it by `ed1`.

`equality_ids` elements are `int`. A scan only reaches them through the delete
files it applies, so the scan checks their values but not their physical type.
The table is unpartitioned, so every delete is global. Equality deletes under a
partition spec, on more than one column, on a column later dropped from the
table, and delete files that carry columns beyond their `equality_ids` columns
are left out; each needs its own table. Float and double columns are left
out because the spec does not allow them as equality delete columns.

## Input

```json
{
  "format-version": 2,
  "description": "Flat schema of long, string and int. One append, then a Parquet equality delete file on data holding \"bravo\" and null, then an upsert: a data file with a new row for id 3, committed with an equality delete file on id.",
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
        "name": "data",
        "required": false,
        "type": "string"
      },
      {
        "id": 3,
        "name": "count",
        "required": false,
        "type": "int"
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
        {"1": "1", "2": "alpha", "3": 10},
        {"1": "2", "2": "bravo", "3": 20},
        {"1": "3", "2": "charlie", "3": 30},
        {"1": "4", "2": null, "3": 40},
        {"1": "5", "2": "echo", "3": 50}
      ]
    },
    {
      "equality-deletes": {
        "file": "ed1",
        "equality-ids": [2],
        "rows": [
          {"2": "bravo"},
          {"2": null}
        ]
      }
    },
    {
      "equality-deletes": {
        "file": "ed2",
        "equality-ids": [1],
        "data-files": [
          {
            "data-file": "b",
            "rows": [
              {"1": "3", "2": "bravo", "3": 300}
            ]
          }
        ],
        "rows": [
          {"1": "3"}
        ]
      }
    }
  ]
}
```
