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

# v3/upgraded-row-lineage-parquet-data

Input to `reference-tables/GenerateTables.java`. The schema and partition spec are
the spec's JSON forms. Rows are written in the spec's single-value JSON keyed by
field ID, with `long` values as strings. The table is created at format version 2.
The first commit appends one data file, `a`. The second appends three, `b`, `c`
and `d`, in one manifest. The third upgrades the table to format version 3 and
writes no snapshot. The fourth deletes `b`, and the fifth appends `e`.

Deleting `b` rewrites the manifest that holds `b`, `c` and `d`. The rewritten
manifest carries `b` as a `DELETED` entry and `c` and `d` as `EXISTING` entries,
in that order, and all three have a null `first_row_id` because they were written
before the upgrade. Its manifest list entry has `first_row_id` 0, and the
manifest that holds `a`, written before the upgrade and carried into the new
snapshot, is assigned `first_row_id` 3.

## Scope

Row lineage in a table upgraded from v2, following
[Row Lineage for Upgraded Tables](https://iceberg.apache.org/spec/#row-lineage-for-upgraded-tables)
and [First Row ID Inheritance](https://iceberg.apache.org/spec/#first-row-id-inheritance).

The two snapshots written before the upgrade have no `first-row-id`, so a reader
must return null for both `_row_id` and `_last_updated_sequence_number` in every
row of them, as the v3 reader requirements in the spec's appendix state for a
data file with a null `first_row_id`.

The first snapshot after the upgrade assigns row IDs to every live data file by
inheritance, including data files that were written before the upgrade and are
carried as `ADDED` or `EXISTING` entries. A reader must assign a null
`first_row_id` from the manifest's `first_row_id` plus the `record_count` of the
preceding live entries with a null `first_row_id`, and must not count the
`DELETED` entry for `b`. `c` then reads row IDs 0 and 1, and `d` reads 2. A
reader that counts `b` returns 3 and 4 for `c` and 5 for `d`: in the fourth
snapshot those are the IDs of `a` and of the first row of `e`, so the scan
returns duplicate row IDs. `_last_updated_sequence_number` is the data sequence
number each file was added with, 1 for `a`, 2 for `c` and `d`, and 4 for `e`.

The manifest that holds `a` was written before the upgrade and has a null
`first_row_id` in the manifest lists of the first two snapshots and 3 in the
manifest lists of the last two. A reader must take the value from the manifest
list of the snapshot it scans, so `a` reads null in the first two snapshots and 3
and 4 in the last two, whatever order the snapshots are scanned in.

The current spec text counts "all data files that preceded the file in the
manifest that also had a null `first_row_id`" and does not say whether a
`DELETED` entry is among them.
[apache/iceberg#19358](https://github.com/apache/iceberg/pull/19358) proposes
that only live entries count. The expected values follow that reading. The spec
calls it a valid approach for a writer to reserve a manifest's
`added_rows_count` plus `existing_rows_count`, which leaves out `DELETED`
entries, and `_row_id` must be unique. The writer here reserves 3 row IDs for
the rewritten manifest and the next manifest starts at 3, so only the live-only
reading keeps the IDs unique.

Deletion vectors and v2 position deletes in an upgraded table, manifests that
already carry `first_row_id` values, and branches that assign different ranges
to the same data file are left to other tables.

## Input

```json
{
  "format-version": 2,
  "description": "Row lineage in a table upgraded from v2. Two v2 appends write data files with no first_row_id; after the upgrade to v3, a delete leaves a DELETED entry with a null first_row_id ahead of EXISTING entries with null first_row_id; a v3 append follows.",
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
        {"1": "2", "2": "bravo"}
      ]
    },
    {
      "data-files": [
        {
          "data-file": "b",
          "rows": [
            {"1": "3", "2": "charlie"},
            {"1": "4", "2": "delta"},
            {"1": "5", "2": "echo"}
          ]
        },
        {
          "data-file": "c",
          "rows": [
            {"1": "6", "2": "foxtrot"},
            {"1": "7", "2": "golf"}
          ]
        },
        {
          "data-file": "d",
          "rows": [
            {"1": "8", "2": "hotel"}
          ]
        }
      ]
    },
    {
      "upgrade-format-version": 3
    },
    {
      "delete-data-file": "b"
    },
    {
      "data-file": "e",
      "rows": [
        {"1": "9", "2": "india"},
        {"1": "10", "2": "juliett"}
      ]
    }
  ]
}
```
