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

# Expression JSON decoding

Reading an expression JSON should produce the same expression in every
implementation. This surface covers the grammar in Appendix B of the
[expressions spec](https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/expressions-spec.md#appendix-b-json-serialization):
value expressions, predicates and the deprecated term-based predicates.

## Assertion

```
project(parse(input)) == decoded
```

for a case with `"valid": true`, and `parse(input)` fails for a case with
`"valid": false`.

Bytes are not compared. The grammar gives one expression several forms: a
literal can be a bare value or a `literal` object, a function reference can be
a string, a list or an object, and a predicate can use `child`/`left`/`right`
or the deprecated `term`/`value`. `decoded` is one normal form per expression,
defined under [Case format](#case-format).

## Scope

This surface reads expression JSON and nothing around it. Writing an
expression back out is out of scope.

Left out, because the spec does not settle them yet:

- Binding to a schema and evaluating, including type promotion and which type
  a literal without `data-type` gets.
- NaN and infinite constants, until their JSON form is settled
  (apache/iceberg-verification#43).
- `true` or `false` as a function argument, which the grammar allows both as a
  boolean literal and as a predicate.
- A reference carrying both `id` and `name`.
- A function reference with `"catalog": null` written out, and an empty-string
  function name.
- The deprecated `bucket[N]` and `truncate[W]` transforms. Appendix A makes
  `N` or `W` the first, `int` argument, but the spec does not say whether that
  argument decodes with `"data-type": "int"` or `null`, or how a reader splits
  `bucket[16]` into the function name and the argument.

## Inputs

Each subdirectory reads one grammar symbol, and a consumer can subscribe to
each on its own.

- `value/` reads an `EXPR`: literals, references and `apply`, with each
  function reference form, nesting and a predicate argument.
- `predicate/` reads a `PREDICATE` in its current form: `true` and `false`,
  `not`, `and`, `or`, the unary tests, the comparisons and the set tests with
  `values` as a list and as a `literals` object.
- `deprecated/` reads a `PREDICATE` in the deprecated term-based form that
  REST services should still accept. An implementation that does not read the
  deprecated form names `deprecated/` as excluded in its own configuration.

Every input and expected value was written by hand from the spec at
apache/iceberg 8224af8c, not taken from an implementation.

## Case format

Each file holds a `cases` array. An example:

```json
{
  "id": "deprecated-term-reference",
  "valid": true,
  "input": { "type": "eq", "term": { "type": "reference", "term": "a" }, "value": 34 },
  "decoded": {
    "type": "eq",
    "left": { "type": "reference", "id": null, "name": "a" },
    "right": { "type": "literal", "value": 34, "data-type": null }
  },
  "clause": "| { \"type\": CMP_OP, \"term\": TERM, \"value\": LITERAL }",
  "spec_ref": "https://github.com/apache/iceberg/blob/8224af8c6628099564f01240072cf823d5f4a9b5/format/expressions-spec.md#backward-compatibility"
}
```

- `id` is a stable name for the case, used to label failures. Ids are unique
  across the surface.
- `valid` is whether parsing should succeed. A `valid: false` case has no
  `decoded`.
- `input` is the expression JSON.
- `decoded` is the expected expression in the normal form below.
- `clause` quotes the spec line the case rests on, and `spec_ref` links it.

`decoded` has one spelling per node:

- A literal is `{"type": "literal", "value": V, "data-type": T}`. `V` is the
  value as single-value JSON from the table spec. `T` is the type the input
  declared, or `null` when it declared none. A bare `VALUE` and a `literal`
  object without `data-type` decode the same way.
- `LITERALS`, in either form, is a list of literals. The `data-type` of a
  `literals` object is copied onto each one.
- A reference is `{"type": "reference", "id": ID, "name": NAME}`, with the
  field the input did not give set to `null`.
- An apply is
  `{"type": "apply", "function": {"catalog": C, "identifier": [...]}, "arguments": [...]}`.
  `C` is `null` when the input gave no catalog. A string function reference
  becomes a one-part `identifier`.
- `true` and `false` are the JSON booleans.
- `not` is `{"type": "not", "child": P}`, and `and` and `or` are
  `{"type": OP, "left": P, "right": P}`.
- A unary test is `{"type": OP, "child": E}`, a comparison is
  `{"type": OP, "left": E, "right": E}`, and a set test is
  `{"type": OP, "child": E, "values": [literal, ...]}`.

A deprecated predicate decodes to the same nodes: `term` becomes `child` or
`left`, `value` becomes `right`, and a name or a deprecated
`{"type": "reference", "term": NAME}` becomes a reference by name. A deprecated
`transform` becomes an apply of
`{"catalog": "iceberg_functions", "identifier": [NAME]}` to its term, because
Appendix A defines the partition transforms as functions in
`iceberg_functions`.

## Procedure

The cases in each subscribed subdirectory are worked through one at a time.

The JSON in `input` is read through the same path the implementation uses to
read an expression, as an `EXPR` in `value/` and as a `PREDICATE` elsewhere.

A case marked `"valid": false` holds input the spec rejects, and the read is
expected to fail. The case passes if it does. If the read succeeds instead, the
case fails, and the parser is more lenient than the spec.

Otherwise the read is expected to succeed. The resulting expression is turned
into the normal form above, with each value read through the implementation's
public accessors, and compared against `decoded`.

The comparison is exact, with one exception: a `null` `data-type` in
`decoded` matches whatever type the reader gave the literal. Object keys are
compared as sets, and every array is compared in order, because argument and
value order is part of the expression. A JSON number and a JSON string are
different values.

Every difference in a case is reported, not only the first. A report names the
subdirectory, the case and the path, reading like
`predicate/in-values-list values[1].data-type`.

## Notes

`data-type` is `null` for a literal whose input declared no type. This departs
from the repository rule that `null` is a decoded value: here it records that
no type was declared. It matches any type, as the Procedure says, because the
spec does not say which type a reader should infer.

Literal values are written as the input gives them. The cases use only `int`,
`string` and `date` values, so no 64-bit or binary value appears.
