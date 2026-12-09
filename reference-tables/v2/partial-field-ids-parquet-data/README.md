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

# v2/partial-field-ids-parquet-data

A table with `schema.name-mapping.default` set and one Parquet data file that
carries field IDs on some columns and not on others. The file has field IDs on
`c1`, `c2`, `c3` and the struct's fields. It has none on the top-level column
`code`.

Each ID-carrying column has a physical name the name mapping does not list (`c1`,
`c2`, and so on), so it resolves only by field ID. The physical column order
differs from the table schema's, inside the struct as well. The ID-less column is
named `code`, which is the name the mapping gives field 4, so a reader that
applied the mapping to this file would read its values as field 4. Field 5,
`added`, is in the table schema and the name mapping and is not in the file.

| Field ID | Table name | Physical name | Field ID in the file |
| -- | -- | -- | -- |
| 1 | `id` | `c1` | yes |
| 2 | `name` | `c2` | yes |
| 3 | `location` | `c3` | yes |
| 6 | `location.lat` | `c3.c6` | yes |
| 7 | `location.lon` | `c3.c7` | yes |
| 4 | `code` | `code` | no |
| 5 | `added` | not in the file | |

## Scope

Partial field IDs in a Parquet data file: the file carries field IDs on most of
its columns, at the top level and inside a struct, and none on one top-level
column whose name the table's name mapping lists. Because the file has field IDs,
the name mapping is not used for it, so the ID-less column is not read as any
table field. The table is unpartitioned and v2, so there is no identity-partition
fallback and no default values, and the fields the file does not provide read as
null.

Partition metadata, default values, other file formats and lists or maps whose
element, key or value has no ID are left out. The spec does not say how a reader
resolves an ID-less child of a field that has an ID, so that case is out of scope
until it does.

## Assertion

Under [Column Projection](https://iceberg.apache.org/spec/#column-projection),
columns are selected by field ID, and the resolution rules, including the name
mapping, apply only to a data file with no field IDs. This file has field IDs, so
`schema.name-mapping.default` is not used. Field 4 is selected by ID and no column
in the file carries ID 4, so it reads as null, as a field the file lacks does in
the spec's projection example. Field 5 is not in the file and reads as null in the
same way.

`expected/scan.json` records the full scan of the only snapshot, keyed by field
ID: every row has fields `1`, `2`, `3`, `6` and `7` read from columns `c1`, `c2`,
`c3`, `c3.c6` and `c3.c7` by ID, and `4` and `5` as explicit null. `long` values
are strings, following the repository convention. The physical column order
differs from the schema's, and the names of the ID-carrying columns are absent
from the name mapping, so neither name nor position can produce these values.
The `code` column holds a non-null value in every row, so a reader that applied
the name mapping would return those values for field 4 instead of null.

## Spec basis

The reading was discussed on dev@iceberg.apache.org in
[Name mapping for data files that carry only some field IDs](https://lists.apache.org/thread/tct2yp45ytsb6dqw1tq7b8gnfnp7jndo).
[apache/iceberg#19037](https://github.com/apache/iceberg/pull/19037) changed the
Column Projection rules to apply to "files with no field ids in a data file", so
a file that carries any field ID is read by ID alone. Field 4 reading as null
follows from that rule and the projection example, in which a projected field ID
the file does not contain is a column of null values.

The rows were derived from the Input under those rules, not from a scan, and
were checked against a read of the data file with no Iceberg library that
resolves each column by its Parquet field ID and ignores columns without one.

## Input

Input to `reference-tables/GenerateTables.java`. The schema, partition spec and
name mapping are the spec's JSON forms. The commit gives the data file's own
schema, whose field IDs key the rows and are written to the file except those in
`without-field-ids`. Rows are in the spec's single-value JSON keyed by field ID,
with `long` values as strings.

```json
{
  "format-version": 2,
  "description": "Name mapping set, and one Parquet data file with field IDs on every column but one top-level column, whose name the mapping lists. ID-carrying columns have names the mapping does not list. One snapshot, three rows.",
  "properties": {
    "schema.name-mapping.default": [
      {"field-id": 1, "names": ["id"]},
      {"field-id": 2, "names": ["name"]},
      {
        "field-id": 3,
        "names": ["location"],
        "fields": [
          {"field-id": 6, "names": ["lat"]},
          {"field-id": 7, "names": ["lon"]}
        ]
      },
      {"field-id": 4, "names": ["code"]},
      {"field-id": 5, "names": ["added"]}
    ]
  },
  "schema": {
    "type": "struct",
    "schema-id": 0,
    "fields": [
      {"id": 1, "name": "id", "required": true, "type": "long"},
      {"id": 2, "name": "name", "required": false, "type": "string"},
      {
        "id": 3,
        "name": "location",
        "required": false,
        "type": {
          "type": "struct",
          "fields": [
            {"id": 6, "name": "lat", "required": true, "type": "double"},
            {"id": 7, "name": "lon", "required": true, "type": "double"}
          ]
        }
      },
      {"id": 4, "name": "code", "required": false, "type": "string"},
      {"id": 5, "name": "added", "required": false, "type": "string"}
    ]
  },
  "partition-spec": {
    "spec-id": 0,
    "fields": []
  },
  "commits": [
    {
      "data-file": "a",
      "file-schema": {
        "type": "struct",
        "schema-id": 0,
        "fields": [
          {"id": 4, "name": "code", "required": false, "type": "string"},
          {"id": 1, "name": "c1", "required": true, "type": "long"},
          {
            "id": 3,
            "name": "c3",
            "required": false,
            "type": {
              "type": "struct",
              "fields": [
                {"id": 7, "name": "c7", "required": true, "type": "double"},
                {"id": 6, "name": "c6", "required": true, "type": "double"}
              ]
            }
          },
          {"id": 2, "name": "c2", "required": false, "type": "string"}
        ]
      },
      "without-field-ids": [4],
      "rows": [
        {"1": "1", "2": "alpha", "3": {"6": 40.7128, "7": -74.006}, "4": "nyc"},
        {"1": "2", "2": null, "3": null, "4": "sfo"},
        {"1": "3", "2": "charlie", "3": {"6": 51.5074, "7": -0.1278}, "4": "lon"}
      ]
    }
  ]
}
```
