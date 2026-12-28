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

# v2/global-equality-deletes-parquet-data

Input to `reference-tables/GenerateTables.java`. The schema and partition spec are
the spec's JSON forms. The first commit appends one data file holding its rows,
written in the spec's single-value JSON keyed by field ID, with `long` values as
strings. The second adds a field to the partition spec, which writes a new spec
and no snapshot. The third appends two data files in one snapshot. Each later
commit adds one Parquet equality delete file, named by `file`, matching on the
field IDs in `equality-ids`, written under the partition spec `spec-id` with the
partition values in `partition`, keyed by partition field name.

## Scope

The partition part of the spec's scope rule for equality delete files:

> An _equality_ delete file must be applied to a data file when all of the
> following are true:
>
> - The data file's data sequence number is _strictly less than_ the delete's
>   data sequence number
> - The data file's partition (both spec id and partition values) is equal [4]
>   to the delete file's partition _or_ the delete file's partition spec is
>   unpartitioned

and, in the same section, "Equality delete files stored with an unpartitioned
spec are applied as global deletes. Otherwise, delete files do not apply to
files in other partitions."

Spec 0 is unpartitioned and holds `a`. Spec 1 partitions by
`identity(category)` and holds `b`, in partition `x`, and `c`, in partition
`y`. `a`, `b` and `c` all hold ids 2 and 7, and `a`'s 7 has `category` `x`.
The `data` column names each row's file, so rows with the same id are told
apart.

`ed1` is written under spec 1 in partition `x` and holds id 7, so it deletes
`b`'s 7 only. A reader that applies it to every data file also deletes `a`'s and
`c`'s 7. `a` was written under spec 0, so its partition does not equal `ed1`'s
even though its row has `category` `x`. A reader that applies a partitioned
delete to data files written under an unpartitioned spec also deletes `a`'s 7.
`ed2` is written under spec 0 and holds id 2, so it is a global delete and
deletes the 2 from `a`, `b` and `c`, including from `b` and `c`, which were
written under a later spec. A reader that applies it only to data files with a
matching partition, or a matching spec id, keeps `b`'s and `c`'s 2.

Every data file is older than both delete files, so sequence numbers decide
nothing here. A partition spec whose fields are all `void` transforms is left
out, because the spec does not say whether it counts as unpartitioned.

The spec id half of partition equality is not covered. Spec 0's partition
tuple is empty and never equals `ed1`'s, so a reader that compares partition
values but ignores the delete's spec id still gets every snapshot right.

## Input

```json
{
  "format-version": 2,
  "description": "Flat schema of long and two strings, with the partition spec evolved from unpartitioned to identity on category. A partitioned equality delete file that deletes from one partition only, then an equality delete file under the unpartitioned spec that deletes from every partition.",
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
        "name": "category",
        "required": false,
        "type": "string"
      },
      {
        "id": 3,
        "name": "data",
        "required": false,
        "type": "string"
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
        {"1": "1", "2": "x", "3": "a1"},
        {"1": "2", "2": "y", "3": "a2"},
        {"1": "7", "2": "x", "3": "a7"}
      ]
    },
    {
      "spec-updates": [
        {"action": "add-field", "name": "category", "source": "category", "transform": "identity"}
      ]
    },
    {
      "data-files": [
        {
          "data-file": "b",
          "rows": [
            {"1": "2", "2": "x", "3": "b2"},
            {"1": "7", "2": "x", "3": "b7"},
            {"1": "8", "2": "x", "3": "b8"}
          ]
        },
        {
          "data-file": "c",
          "rows": [
            {"1": "2", "2": "y", "3": "c2"},
            {"1": "7", "2": "y", "3": "c7"},
            {"1": "9", "2": "y", "3": "c9"}
          ]
        }
      ]
    },
    {
      "equality-deletes": {
        "file": "ed1",
        "equality-ids": [1],
        "spec-id": 1,
        "partition": {"category": "x"},
        "rows": [
          {"1": "7"}
        ]
      }
    },
    {
      "equality-deletes": {
        "file": "ed2",
        "equality-ids": [1],
        "spec-id": 0,
        "rows": [
          {"1": "2"}
        ]
      }
    }
  ]
}
```
