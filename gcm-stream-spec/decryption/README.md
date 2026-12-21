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

# AES GCM Stream decryption

Reading an AES GCM Stream file with its key, AAD prefix and trusted file length
returns the same plaintext in every implementation, and a malformed or tampered
file is rejected. The
[AES GCM Stream specification](https://iceberg.apache.org/gcm-stream-spec/)
(`format/gcm-stream-spec.md`) is the source of truth for this surface.

## Assertion

```
valid:   read_all(open(file, key, aad_prefix, file_length)) == expand(decoded)
invalid: open(file, key, aad_prefix, file_length) or read_all(...) fails
```

Ciphertext is an input here, not an expected value. Writers choose random
nonces, so no writer is expected to reproduce these bytes. Writing is covered
by the [encryption surface](../encryption/README.md).

## Scope

Consumers subscribe by subdirectory. Each holds a `cases.json` and the `.ags1`
files its cases read.

- `aes-128/` - one byte, a partial block, one full block, and a full block
  followed by a one-byte block, with an empty and a binary AAD prefix.
  Malformed headers and blocks, changed bytes, a wrong prefix or block index,
  and a last block removed against a trusted length.
- `aes-192/` and `aes-256/` - one partial block with a binary AAD prefix, under
  192-bit and 256-bit keys.

The spec supports all three key sizes. Passing one directory makes no claim
about the others.

Every file declares a `BlockLength` of 1,048,576 bytes. This is one valid
choice of `BlockLength`, and the cases do not require that other block lengths
be rejected. The full-block files are larger than 100 KB because a block
boundary cannot be exercised with less than one full block, and 1 MiB is the
block length existing readers support. The `.ags1` files total about 2 MiB.

## Case format

Each `cases.json` holds a `cases` array. A case has this shape:

```json
{
  "id": "partial-binary-prefix",
  "valid": true,
  "input": {
    "file": "partial-binary-prefix.ags1",
    "key": "000102030405060708090A0B0C0D0E0F",
    "aad_prefix": "0080FF7F00102030",
    "file_length": "293"
  },
  "decoded": { "length": "257", "repeat": "000102...FA" },
  "clause": "Additional Authenticated Data: The block AAD is a direct concatenation of the prefix and suffix parts.",
  "spec_ref": "format/gcm-stream-spec.md#additional-authenticated-data"
}
```

| field | meaning |
| --- | --- |
| `id` | case id, unique within this surface |
| `valid` | whether opening and reading the whole file must succeed |
| `input.file` | the `.ags1` file, relative to this `cases.json` |
| `input.key` | the AES key |
| `input.aad_prefix` | the AAD prefix; `""` is an empty prefix |
| `input.file_length` | the trusted length of the **encrypted** file, in bytes |
| `decoded.length` | the plaintext length in bytes; only on a valid case |
| `decoded.repeat` | the plaintext's repeating byte pattern; only on a valid case |
| `clause` | the spec sentence the case pins, quoted verbatim after its section heading |
| `spec_ref` | anchor into `format/gcm-stream-spec.md` |

Keys, prefixes and patterns are bytes written as uppercase hex, two digits per
byte. Pass the decoded bytes to the cipher, not the hex text. Lengths are
decimal strings, because file lengths are 64-bit.

The expected plaintext is `decoded.repeat` repeated from the start and cut to
exactly `decoded.length` bytes:

```
pattern = from_hex(decoded.repeat)
expected[i] = pattern[i % len(pattern)] for 0 <= i < int(decoded.length)
```

The pattern is 251 bytes, so adjacent full blocks hold different plaintext.

Some cases share a file and change only the key, prefix or trusted length. For
example, `dropped-last-block` reads `one-full-block.ags1` with the trusted
length of `partial-last-block.ags1`, whose first block it is.

## Procedure

For each case in a subscribed directory:

1. Decode the key and prefix, parse the trusted length as a 64-bit integer, and
   open `input.file` as binary input. A missing file, an unsupported key size
   or a harness error fails the run. It does not count as an expected rejection.
2. Give the reader `input.file_length` through the same path the implementation
   uses for a length from trusted metadata. Do not replace it with the file's
   size on disk, and do not reject a mismatch in the harness. The spec's
   [File length](https://iceberg.apache.org/gcm-stream-spec/#file-length) rule
   is the reader's to enforce.
3. Open a decrypting stream and read to the end. A reader may validate lazily,
   so opening the stream or reporting its length does not pass a case.
4. For `valid: true`, the read must succeed and return exactly
   `expand(decoded)`. Missing bytes, extra bytes, or a different byte at any
   offset fail the case.
5. For `valid: false`, opening or reading must fail. A clean end of stream
   fails the case, even after part of the plaintext. The error type, message
   and the point it is raised are not asserted, and a reader may return
   earlier authenticated blocks before it fails.

Label a failure `<subdirectory>/<case-id>`, with the first differing plaintext
offset where there is one, for example `aes-128/partial-last-block plaintext[1048576]`.

## Provenance

These are additions derived from the spec's
[File structure](https://iceberg.apache.org/gcm-stream-spec/#file-structure),
[Cipher Block structure](https://iceberg.apache.org/gcm-stream-spec/#cipher-block-structure)
and [Additional Authenticated Data](https://iceberg.apache.org/gcm-stream-spec/#additional-authenticated-data)
sections:

- The header is `41475331` (`AGS1`) followed by `00001000`, 1,048,576 as four
  little-endian bytes.
- Each block is a 12-byte nonce, the unpadded AES-GCM ciphertext, and a 16-byte
  tag.
- A block's AAD is the prefix followed by its zero-based index as four
  little-endian bytes. `partial-last-block` tells a little-endian index from a
  big-endian one at block 1.
- Each invalid case changes one property of a valid file, which its `clause`
  rules out.

[`dev/generate-gcm-stream.py`](../../dev/generate-gcm-stream.py) builds every
file with the general-purpose AES-GCM of the `cryptography` package, not with an
Iceberg implementation. Keys and plaintext are fixed synthetic values. The
nonces were drawn once from an OS random source and are recorded in the
generator, so the files reproduce. These keys and nonces are published test
data and protect nothing.

`make reproduce` regenerates every file in memory and fails unless the
committed `.ags1` files match byte for byte and each `cases.json` matches by
value. `make validate` checks each case's key size against its directory, that
its file exists, and that a valid case's trusted length is the length its
header and plaintext imply. Neither runs a reader; consumers run the procedure
above.

## Left out on purpose

- Empty plaintext. The spec requires a non-zero last block, while Java writes
  one empty block for empty plaintext and rejects files shorter than that.
  Neither the eight-byte header-only form nor the form with one empty block is
  given an expectation until
  [apache/iceberg#18219](https://github.com/apache/iceberg/issues/18219) is
  settled.
- Other block lengths and large block indices. These can be added as further
  subdirectories without changing the assertion.
- Seeking, key metadata, key management and nonce quality, which are separate
  assertions.
