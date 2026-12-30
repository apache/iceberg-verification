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

# AES GCM Stream encryption

Writing a plaintext as an AES GCM Stream file produces a file with the header,
length and block layout the spec fixes, and every block decrypts with a plain
AES-GCM cipher under the spec's AAD. The
[AES GCM Stream specification](https://iceberg.apache.org/gcm-stream-spec/)
(`format/gcm-stream-spec.md`) is the source of truth for this surface.

## Assertion

```
out = write(expand(input.plaintext), key, aad_prefix, block_length)
out[0:8] == from_hex(decoded.header)
len(out) == decoded.file_length
blocks(out) has decoded.block_count blocks, block i of plaintext length
  min(block_length, plaintext_length - i * block_length)
concat(aes_gcm_decrypt(key, nonce_i, ciphertext_i || tag_i, aad_prefix || le32(i)))
  == expand(input.plaintext)
nonce_i are pairwise distinct
```

Bytes past the header are not compared. Writers draw a random nonce for each
block, so two spec-valid writers produce different ciphertext for the same
plaintext. The layout and the decrypted blocks are what the spec fixes.

## Scope

Consumers subscribe by subdirectory. Each holds a `cases.json` and no binary
files.

- `aes-128/` - one byte, a partial block, exactly one full block, and a full
  block followed by a one-byte block, with an empty and a binary AAD prefix.
- `aes-192/` and `aes-256/` - one partial block with a binary AAD prefix, under
  192-bit and 256-bit keys.

Every case writes with a `BlockLength` of 1,048,576 bytes, the block length
existing writers use. A writer that cannot use that block length skips the
surface.

## Case format

Each `cases.json` holds a `cases` array. A case has this shape:

```json
{
  "id": "partial-last-block",
  "valid": true,
  "input": {
    "key": "000102030405060708090A0B0C0D0E0F",
    "aad_prefix": "0080FF7F00102030",
    "block_length": "1048576",
    "plaintext": { "length": "1048577", "repeat": "000102...FA" }
  },
  "decoded": { "header": "4147533100001000", "file_length": "1048641", "block_count": 2 },
  "clause": "Additional Authenticated Data: an AAD suffix - the block sequence number in the file, as an int in a 4-byte little-endian form.",
  "spec_ref": "https://github.com/apache/iceberg/blob/61fbae0881737526519cfd5e2cc2dd5aa2b59b28/format/gcm-stream-spec.md#additional-authenticated-data"
}
```

| field | meaning |
| --- | --- |
| `id` | case id, unique within this surface |
| `valid` | always `true`; this surface has no rejected inputs |
| `input.key` | the AES key |
| `input.aad_prefix` | the AAD prefix; `""` is an empty prefix |
| `input.block_length` | the plaintext `BlockLength` to write with, in bytes |
| `input.plaintext` | the plaintext, as a `length` and a repeating `repeat` pattern |
| `decoded.header` | the expected first eight bytes of the file |
| `decoded.file_length` | the expected length of the encrypted file, in bytes |
| `decoded.block_count` | the expected number of cipher blocks |
| `clause` | the spec sentence the case pins, quoted verbatim after its section heading |
| `spec_ref` | link to that section of `format/gcm-stream-spec.md` at an apache/iceberg commit |

Keys, prefixes, patterns and the header are bytes written as uppercase hex, two
digits per byte. Lengths are decimal strings, because file lengths are 64-bit.
The plaintext is `repeat` repeated from the start and cut to exactly `length`
bytes, as in the [decryption surface](../decryption/README.md#case-format).

## Procedure

For each case in a subscribed directory:

1. Expand the plaintext and decode the key and prefix.
2. Write the whole plaintext through the implementation's AES GCM Stream
   writer with the key, prefix and block length, then close it.
3. Compare the first eight bytes with `decoded.header` and the file length with
   `decoded.file_length`.
4. Split the rest into blocks: each block but the last is
   `12 + block_length + 16` bytes, and the last holds what remains. Compare the
   count with `decoded.block_count`.
5. Decrypt each block with a general-purpose AES-GCM cipher, not the
   implementation's own stream reader. Use the first 12 bytes as the nonce, the
   last 16 as the tag, and the prefix followed by the block index as four
   little-endian bytes as the AAD. Every block must authenticate, and the
   decrypted blocks in order must equal the expanded plaintext.
6. Check that no two blocks share a nonce.

Reading the file back with the implementation's own reader is not enough. A
reader and writer that share a mistake, such as a big-endian block index, agree
with each other and still disagree with the spec.

Label a failure `<subdirectory>/<case-id>` and the failing check, for example
`aes-128/partial-last-block file_length` or `aes-128/partial-last-block block[1]`.

## Provenance

These are additions derived from the spec's
[File structure](https://iceberg.apache.org/gcm-stream-spec/#file-structure),
[Cipher Block structure](https://iceberg.apache.org/gcm-stream-spec/#cipher-block-structure)
and [Additional Authenticated Data](https://iceberg.apache.org/gcm-stream-spec/#additional-authenticated-data)
sections. The expected file length is
`8 + plaintext_length + 28 * ceil(plaintext_length / block_length)`: an 8-byte
header, and a 12-byte nonce and 16-byte tag around each unpadded block.

Keys, prefixes and plaintexts are the fixed synthetic values the
[decryption surface](../decryption/README.md#provenance) uses. The expected
values follow from the formula above, with no implementation involved.
`make validate` recomputes each header, file length and block count from the
case input.

## Left out on purpose

- Empty plaintext. Whether a writer emits a header alone or one empty block is
  unsettled, see
  [apache/iceberg#18219](https://github.com/apache/iceberg/issues/18219).
- The exact ciphertext, and nonce randomness beyond distinct nonces within one
  file. The spec calls for RBG-based nonces, which a fixture cannot test.
- Other block lengths, and writes split across many calls. A stream writer's
  output does not depend on how its input was split.
