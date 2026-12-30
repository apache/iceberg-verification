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

# Read restrictions

For each `valid: true` case, read the selected field with the required column
projection and compare its type and value exactly.

```text
read_field(input.field, input.read-restrictions, input.value) == decoded
```

A `valid: false` case passes if the query fails.
Report failures by action directory and case ID.

## Inputs

Each action directory under `required-column-projections/` can be run on its
own.

- `mask-alphanum/` covers the spec example, null preservation, Unicode
  masking, a non-null value on a required field, and an empty string.
- `replace-with-null/` covers replacing a non-null value on an optional field,
  preserving a null input, and rejecting the action on a required field.

## Case format

- `input.field` is the table schema field, including its ID, Iceberg type and
  whether it is required. The query reads this field.
- `input.read-restrictions` is the REST catalog's `ReadRestrictions` object.
  The projection targets `input.field.id`.
- `input.value` is the original field value in a single input row.
- `decoded` gives the expected Iceberg type and value for the original field
  ID. A JSON `null` is an expected value. A rejected case has no `decoded`.

Consumers can apply the restriction through their reader with one in-memory
row. The cases assert the returned field value or query failure. They leave
transport, storage encoding and error details to the implementation.

## Fixture provenance

Each `cases.json` file is hand-authored from the pinned REST OpenAPI clauses
cited in its cases. The masking example comes from the specification. The
Unicode input includes ASCII and non-ASCII digits, a supplementary character,
a combining mark, and punctuation. The mask applies to each code point,
including the combining mark. In the required-field masking case, `A` becomes
`x`, the hyphen stays, and `7` becomes `n`. An empty string has no code points
to replace. The rejection case uses a non-null input on a required field to
isolate the restriction error.
