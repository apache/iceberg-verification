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

## Scope

This unpartitioned v2 table exercises a Parquet file with one top-level
column missing its field ID. The physical order differs from the table
schema's, including inside the struct. The name mapping lists `code` but
omits the physical names of the columns that carry IDs.

`code` is the first physical column on purpose: a reader that decides from the
first column alone whether a file has field IDs fails here. The table does not
cover a column without an ID in any other position.

| Field ID | Table name | Physical name | Field ID in the file |
| -- | -- | -- | -- |
| 1 | `id` | `c1` | yes |
| 2 | `name` | `c2` | yes |
| 3 | `location` | `c3` | yes |
| 6 | `location.lat` | `c3.c6` | yes |
| 7 | `location.lon` | `c3.c7` | yes |
| 4 | `code` | `code` | no |
| 5 | `added` | not in the file | |

[Column Projection](https://github.com/apache/iceberg/blob/457e5d14d8bac878a33b5543e31b3791c7866757/format/spec.md#column-projection)
scopes its fallback rules to one kind of file: "Values for files with no field
ids in a data file must be resolved according the following rules". It says
nothing about a file where only some columns have IDs.

This table reads that clause as limiting the name mapping to files with no
field IDs at all, following the
[dev@ discussion](https://lists.apache.org/thread/tct2yp45ytsb6dqw1tq7b8gnfnp7jndo).
This file has IDs, so the non-null values in `code` cannot supply field 4. Both
field 4 and the absent field 5 read as null in every row.

This table leaves out partition fallback, defaults and ID-less children of
lists and maps. The spec does not settle how to resolve those children.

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
