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

# v3/row-lineage-parquet-data

Input to `reference-tables/GenerateTables.java`. The schema and partition spec are
the spec's JSON forms. Rows are written in the spec's single-value JSON keyed by
field ID, with `long` values as strings. The first commit appends one data file.
The second appends two data files in one snapshot. The third is an overwrite that
replaces data file `a` with `a2`, whose rows also carry the row lineage columns
`_row_id` (field ID 2147483540) and `_last_updated_sequence_number` (field ID
2147483539). The fourth rewrites the live data manifests into one.

`a2` copies the three rows of `a` with their row IDs, in a different order,
updates the `data` of id 2, and adds id 7. Following
[Row lineage assignment](https://iceberg.apache.org/spec/#row-lineage-assignment),
the writer keeps the copied rows' `_last_updated_sequence_number`, writes it as
null for the updated row and the added row, and writes a null `_row_id` for the
added row.

## Scope

Row lineage: two appends that assign row IDs by inheritance, an overwrite that
writes some row IDs and sequence numbers explicitly and leaves others null, and a
manifest rewrite that turns every live data file into an EXISTING entry with an
explicit `first_row_id`.

The two appends write six rows across three data files, so IDs must be assigned
in commit order and across files. The overwrite copies the first file's three
rows, updates one of them and adds a new one. A reader must return a non-null
`_row_id` or `_last_updated_sequence_number` as stored, and inherit a null one
from the data file's `first_row_id` plus the row's position and from the file's
data sequence number. The copied rows are stored out of position order, so a
reader that derives their IDs from position returns wrong values. Snapshot 3
assigns `first_row_id` 6 to `a2`, so the added row, at position 3, reads `_row_id`
9: IDs 6 to 8 are assigned but unused. A reader that treats the two columns as
ordinary columns returns null for those rows.

The manifest rewrite writes `b`, `c` and `a2` as EXISTING entries with explicit
`first_row_id` values and their original data sequence numbers, in a manifest
whose own `first_row_id` and sequence number differ from them. A reader must use
an entry's explicit `first_row_id`, not one inherited from the manifest, so the
fourth snapshot reads the same rows as the third. The writer still assigns the
merged manifest a `first_row_id` and counts its existing rows in the snapshot's
`added-rows`, an upper bound the spec allows, so `next-row-id` advances although
no row gets a new ID.

Deletion vectors combined with row lineage, tables upgraded from v2 with null
`first_row_id` values, and updates through equality deletes are left to other
tables, as are other v3 features.

## Input

```json
{
  "format-version": 3,
  "description": "Row lineage. Two appends assign row IDs by inheritance; an overwrite then writes some row IDs and sequence numbers explicitly and leaves others null; a manifest rewrite carries every live data file as an EXISTING entry with an explicit first_row_id.",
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
        {"1": "1", "2": "alpha"},
        {"1": "2", "2": "bravo"},
        {"1": "3", "2": "charlie"}
      ]
    },
    {
      "data-files": [
        {
          "data-file": "b",
          "rows": [
            {"1": "4", "2": "delta"},
            {"1": "5", "2": "echo"}
          ]
        },
        {
          "data-file": "c",
          "rows": [
            {"1": "6", "2": "foxtrot"}
          ]
        }
      ]
    },
    {
      "overwrite": {
        "replaces": "a",
        "data-file": "a2",
        "rows": [
          {"1": "3", "2": "charlie", "2147483540": "2", "2147483539": "1"},
          {"1": "1", "2": "alpha", "2147483540": "0", "2147483539": "1"},
          {"1": "2", "2": "bravo-updated", "2147483540": "1", "2147483539": null},
          {"1": "7", "2": "golf", "2147483540": null, "2147483539": null}
        ]
      }
    },
    {
      "rewrite-manifests": true
    }
  ]
}
```
