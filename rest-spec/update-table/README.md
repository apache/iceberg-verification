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

# REST updateTable

A single-table commit through the REST catalog's
[`updateTable`](https://github.com/apache/iceberg/blob/420032016591094ebc0b4c7ac072b50d4b184a30/open-api/rest-catalog-open-api.yaml#L1170-L1185)
operation produces one of the outcomes the spec allows for its requirements.

## Assertion

```
{"responses": responses, "refs": refs} ∈ allowed
```

`responses` is the HTTP status code of each request, in request order. `refs`
is the table metadata's `refs` once every request has a response.

## Scope

Covered: the `assert-ref-snapshot-id` requirement on `main`, the 400 response to
a requirement type the server does not know
([L1184-L1185](https://github.com/apache/iceberg/blob/420032016591094ebc0b4c7ac072b50d4b184a30/open-api/rest-catalog-open-api.yaml#L1184-L1185)),
and the 409 response to a requirement that does not hold
([L1222-L1224](https://github.com/apache/iceberg/blob/420032016591094ebc0b4c7ac072b50d4b184a30/open-api/rest-catalog-open-api.yaml#L1222-L1224)).
Every case sends its requests in sequence.

Left out: every other requirement and update, refs other than `main`,
multi-table commits, and responses whose commit state is unknown
([L1233](https://github.com/apache/iceberg/blob/420032016591094ebc0b4c7ac072b50d4b184a30/open-api/rest-catalog-open-api.yaml#L1233)).
Concurrent requests are left out as well. A client cannot force two requests
to race on a server, so a concurrent case would clarify the spec rather than
test a server.

Each subdirectory holds the cases for one behavior, so a server can run or skip
it as a unit:

- `assert-ref-snapshot-id`: the `assert-ref-snapshot-id` requirement on `main`.
- `unknown-type`: requirement types the server does not know.

## Case format

Each case has `id`, `clause` and `spec_ref`, and:

- `input.setup`: the operations that prepare the table, sent in order. Each is
  an `operationId` from the REST catalog OpenAPI spec and its `request` body:
  `createNamespace`, then `createTable`, then `updateTable` commits. The setup
  sets the table's format version to 2 with `upgrade-format-version`, and in
  most cases creates `main` at snapshot `1`.
- `input.order`: `sequential` sends each request after the previous one has a
  response.
- `input.requests`: the `updateTable` operations under test. Each request
  carries one requirement and two updates: `add-snapshot`, and
  `set-snapshot-ref` setting `main` to the added snapshot.
- `allowed`: every outcome the spec permits. An outcome is the status code of
  each request, in request order, and the table metadata's `refs` once every
  request has a response, each ref with its `type` and `snapshot-id`. More than
  one outcome means the spec permits more than one.

Request bodies are written as on the wire, except that snapshot IDs, sequence
numbers and timestamps are strings, as `CONTRIBUTING.md` requires for 64-bit
integers; a request sends them as JSON numbers. `null` is written out. Each
`manifest-list` is a location under the sentinel prefix
`file:/tmp/iceberg-verification/`; no file exists there, and no case depends on
reading it.

A server may reject a snapshot whose `timestamp-ms` is earlier than the table's
last update, and the table is created when the case runs. The `timestamp-ms`
values in a case therefore give only the order of its snapshots: a client sends
the current time in their place, later for each snapshot than for the one
before.

## Procedure

For each case:

1. Send each operation in `input.setup`, in order, with `timestamp-ms` replaced
   as described above. Each must succeed.
2. Send each operation in `input.requests` the same way, in order, and record
   each status code.
3. Load the table with `loadTable` and read `refs` from its metadata, keeping
   each ref's `type` and `snapshot-id`.
4. Pass if the status codes and those refs, as one outcome, equal an element of
   `allowed`. Otherwise fail, labeled `<case-id>`.
5. Drop the table and the namespace.

## Spec evolution

Each case's `spec_ref` links the clause at an `apache/iceberg` commit SHA, and
the schema requires one. When the spec changes:

- A behavior the spec adds gets new cases, pinned to the commit that adds it.
- A behavior the spec deprecates keeps its cases. They are marked deprecated,
  with a link to the deprecating clause.
- A behavior the spec removes or gives a new meaning freezes the cases for the
  old text. New cases pinned to the new commit cover the new text. An existing
  case's `allowed` is never widened.

A consumer that needs a stable set of cases pins a commit of this repository.
