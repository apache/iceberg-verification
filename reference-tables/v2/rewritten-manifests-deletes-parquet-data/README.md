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

# v2/rewritten-manifests-deletes-parquet-data

Input to `reference-tables/GenerateTables.java`. The schema and partition spec are
the spec's JSON forms. The first commit appends one data file holding its rows,
written in the spec's single-value JSON keyed by field ID, with `long` values as
strings. The second adds one Parquet equality delete file, named by `file`,
matching on the field IDs in `equality-ids`, and holding the listed rows in the
same JSON form. The third rewrites the live data manifests into one.

## Scope

Sequence number inheritance for data and delete files, as the spec states it:

> When reading, sequence numbers are inherited by replacing `null` with the
> manifest's sequence number from the snapshot root file.

> The data sequence number is inherited only if the entry status is ADDED or
> MODIFIED. [...] When writing an existing file to a new manifest or marking an
> existing file as deleted, the data and file sequence numbers must be non-null
> and set to the original values that were either inherited or provided at the
> commit time.

The equality delete scope rule decides which rows survive: a delete applies when
"the data file's data sequence number is _strictly less than_ the delete's data
sequence number".

`a` is added at sequence number 1 and `ed1`, which matches on `id` (ID 1) and
holds 2, at sequence number 2. Both entries are ADDED with a null sequence
number, so they inherit 1 and 2 from their manifests, and `ed1` deletes id 2
from `a`. The manifest rewrite, at sequence number 3, writes `a` to a new
manifest as an EXISTING entry with its data sequence number 1 set explicitly,
and keeps the delete manifest as it was. `a` is still older than `ed1`, so id 2
stays deleted.

A reader that gives the EXISTING entry its manifest's sequence number reads `a`
at 3, so `ed1` no longer applies and id 2 comes back at the third snapshot. A
reader that reads a null sequence number as 0 instead of inheriting gives `ed1`
0, which is not greater than `a`'s 0 or 1, so id 2 comes back at the second and
third snapshots.

An EXISTING entry with a null sequence number is left out, because the spec
requires a non-null value but does not say what a reader does with one. The
file sequence number is also inherited, but a scan does not use it, so this
table does not check it.

## Input

```json
{
  "format-version": 2,
  "description": "Flat schema of long and string. One append, then a Parquet equality delete file on id, then a manifest rewrite that carries the data file as an EXISTING entry with an explicit data sequence number older than the delete's.",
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
      "equality-deletes": {
        "file": "ed1",
        "equality-ids": [1],
        "rows": [
          {"1": "2"}
        ]
      }
    },
    {
      "rewrite-manifests": true
    }
  ]
}
```
