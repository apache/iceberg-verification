#!/usr/bin/env python3
#
# Licensed to the Apache Software Foundation (ASF) under one
# or more contributor license agreements.  See the NOTICE file
# distributed with this work for additional information
# regarding copyright ownership.  The ASF licenses this file
# to you under the Apache License, Version 2.0 (the
# "License"); you may not use this file except in compliance
# with the License.  You may obtain a copy of the License at
#
#   http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing,
# software distributed under the License is distributed on an
# "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
# KIND, either express or implied.  See the License for the
# specific language governing permissions and limitations
# under the License.
"""Generate the AES GCM Stream fixtures under gcm-stream-spec/.

Builds every AGS1 file from the spec with a general-purpose AES-GCM provider
and fixed keys, prefixes and nonces, so the output is reproducible. With
--check, compares the committed files instead of writing them: AGS1 files byte
for byte, cases.json by parsed value so Prettier owns their formatting.
"""

import argparse
import json
import struct
import sys
from pathlib import Path

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

ROOT = Path(__file__).resolve().parents[1] / "gcm-stream-spec"
SPEC = "format/gcm-stream-spec.md"
BLOCK_LENGTH = 1024 * 1024
HEADER = b"AGS1" + struct.pack("<I", BLOCK_LENGTH)
NONCE_LENGTH = 12
TAG_LENGTH = 16
PREFIX = bytes.fromhex("0080FF7F00102030")
PATTERN = bytes(range(251))
KEY_SIZES = (128, 192, 256)
# Sampled once from an OS random source; fixed so the fixtures reproduce.
NONCES = [
    bytes.fromhex(value)
    for value in (
        "6BA2E12DD3A4634E1C63FA08",
        "178332E7F513875448770A82",
        "3C97FE6EDDB70F7021FFC1B2",
        "B11111C67F35E15DE74001CC",
        "8ADCC006EB953B5A901CC442",
        "3FC501D5F8DBADBF8690CB53",
        "8A2512FBB6CBFE05A1A465EF",
        "B48970AF177306C0A9E4CE46",
        "075E06A0209CF2411D2720E5",
    )
]
# Each clause quotes format/gcm-stream-spec.md verbatim, after its section heading.
CLAUSES = {
    "magic": (
        "file-structure",
        'File structure: `Magic` is four bytes 0x41, 0x47, 0x53, 0x31 ("AGS1", short for: AES GCM Stream, version 1)',
    ),
    "block-length": (
        "file-structure",
        "File structure: `BlockLength` is four bytes (little endian) integer keeping the length of the equal-size "
        "split blocks before encryption.",
    ),
    "nonce": ("cipher-block-structure", "Cipher Block structure: `nonce` is the AES GCM nonce, with a length of 12 bytes."),
    "tag": ("cipher-block-structure", "Cipher Block structure: `tag` is the AES GCM tag, with a length of 16 bytes."),
    "last-block": ("cipher-block-structure", "Cipher Block structure: The last block has a non-zero length <= `BlockLength`."),
    "no-padding": (
        "cipher-block-structure",
        "Cipher Block structure: AES GCM Stream encrypts all blocks by the GCM cipher, without padding.",
    ),
    "authentication": (
        "cipher-block-structure",
        "Cipher Block structure: The output is a ciphertext with the length equal to that of plaintext, and a 16-byte "
        "authentication tag used to verify the ciphertext and AAD integrity.",
    ),
    "aad": (
        "additional-authenticated-data",
        "Additional Authenticated Data: The block AAD is a direct concatenation of the prefix and suffix parts.",
    ),
    "aad-suffix": (
        "additional-authenticated-data",
        "Additional Authenticated Data: an AAD suffix - the block sequence number in the file, as an int in a 4-byte "
        "little-endian form.",
    ),
    "key-sizes": (
        "encryption-algorithm",
        "Encryption algorithm: AES GCM Stream uses the standard AES GCM cipher, and supports all AES key sizes: 128, "
        "192 and 256 bits.",
    ),
    "file-length": (
        "file-length",
        "File length: the reader implementations of the AES GCM Stream must use the file length value taken from a "
        "trusted source (such as a signed file metadata), and not from the file system.",
    ),
}


def hex_bytes(value):
    return value.hex().upper()


def plaintext(length):
    return (PATTERN * (length // len(PATTERN) + 1))[:length]


def plaintext_rule(length):
    return {"length": str(length), "repeat": hex_bytes(PATTERN[: min(length, len(PATTERN))])}


def block_aad(prefix, index):
    return prefix + struct.pack("<I", index)


def cipher_block(key, prefix, nonce, data, index):
    return nonce + AESGCM(key).encrypt(nonce, data, block_aad(prefix, index))


def encrypted_length(length):
    blocks = -(-length // BLOCK_LENGTH)
    return len(HEADER) + length + blocks * (NONCE_LENGTH + TAG_LENGTH)


class Surface:
    def __init__(self, name):
        self.name = name
        self.cases = {f"aes-{bits}": [] for bits in KEY_SIZES}
        self.files = {}

    def add_file(self, directory, file_name, data):
        path = Path(self.name) / directory / file_name
        if self.files.get(path, data) != data:
            raise ValueError(f"conflicting bytes for {path}")
        self.files[path] = data

    def add_case(self, directory, case_id, valid, case_input, decoded, clause):
        anchor, quote = CLAUSES[clause]
        case = {"id": case_id, "valid": valid, "input": case_input}
        if valid:
            case["decoded"] = decoded
        case["clause"] = quote
        case["spec_ref"] = f"{SPEC}#{anchor}"
        self.cases[directory].append(case)

    def outputs(self):
        out = dict(self.files)
        for directory, cases in self.cases.items():
            out[Path(self.name) / directory / "cases.json"] = cases_json(cases)
        return out


def cases_json(cases):
    return (json.dumps({"cases": cases}, indent=2, ensure_ascii=False) + "\n").encode()


def key_cases():
    yield "aes-128", "", bytes(range(16)), "partial-empty-prefix", b"", 17, NONCES[0], "aad"
    yield "aes-128", "", bytes(range(16)), "partial-binary-prefix", PREFIX, 257, NONCES[1], "aad"
    for bits, nonce in ((192, NONCES[2]), (256, NONCES[3])):
        directory = f"aes-{bits}"
        yield directory, f"{directory}-", bytes(range(bits // 8)), "partial-binary-prefix", PREFIX, 257, nonce, "key-sizes"


def build_decryption():
    surface = Surface("decryption")

    def add(directory, case_id, file_name, data, key, prefix, valid, clause, length=None, file_length=None):
        surface.add_file(directory, file_name, data)
        surface.add_case(
            directory,
            case_id,
            valid,
            {
                "file": file_name,
                "key": hex_bytes(key),
                "aad_prefix": hex_bytes(prefix),
                "file_length": str(len(data) if file_length is None else file_length),
            },
            plaintext_rule(length) if valid else None,
            clause,
        )

    for directory, id_prefix, key, name, prefix, length, nonce, clause in key_cases():
        data = HEADER + cipher_block(key, prefix, nonce, plaintext(length), 0)
        add(directory, id_prefix + name, f"{name}.ags1", data, key, prefix, True, clause, length=length)

    directory = "aes-128"
    key = bytes(range(16))
    base = surface.files[Path("decryption") / directory / "partial-binary-prefix.ags1"]

    one_byte = HEADER + cipher_block(key, PREFIX, NONCES[4], plaintext(1), 0)
    add(directory, "one-byte", "one-byte.ags1", one_byte, key, PREFIX, True, "no-padding", length=1)

    full = plaintext(BLOCK_LENGTH + 1)
    first = cipher_block(key, PREFIX, NONCES[5], full[:BLOCK_LENGTH], 0)
    second = cipher_block(key, PREFIX, NONCES[6], full[BLOCK_LENGTH:], 1)
    add(directory, "one-full-block", "one-full-block.ags1", HEADER + first, key, PREFIX, True, "last-block", BLOCK_LENGTH)
    add(
        directory,
        "partial-last-block",
        "partial-last-block.ags1",
        HEADER + first + second,
        key,
        PREFIX,
        True,
        "aad-suffix",
        length=BLOCK_LENGTH + 1,
    )

    for name, offset, clause in (
        ("wrong-magic", 0, "magic"),
        ("changed-nonce", 8, "authentication"),
        ("changed-ciphertext", 20, "authentication"),
        ("changed-tag", len(base) - 1, "authentication"),
    ):
        changed = bytearray(base)
        changed[offset] ^= 1
        add(directory, name, f"{name}.ags1", bytes(changed), key, PREFIX, False, clause)

    for name, data, clause in (
        ("truncated-header", HEADER[:7], "block-length"),
        ("truncated-nonce", base[:19], "nonce"),
        ("truncated-tag", base[:-1], "tag"),
    ):
        add(directory, name, f"{name}.ags1", data, key, PREFIX, False, clause)

    for name, prefix in (("wrong-aad-prefix", PREFIX[:-1] + bytes([PREFIX[-1] ^ 1])), ("missing-aad-prefix", b"")):
        add(directory, name, "partial-binary-prefix.ags1", base, key, prefix, False, "aad")

    wrong_index = HEADER + cipher_block(key, PREFIX, NONCES[7], plaintext(17), 1)
    add(directory, "wrong-block-index", "wrong-block-index.ags1", wrong_index, key, PREFIX, False, "aad-suffix")
    nonce = NONCES[8]
    missing_suffix = HEADER + nonce + AESGCM(key).encrypt(nonce, plaintext(17), PREFIX)
    add(directory, "missing-aad-suffix", "missing-aad-suffix.ags1", missing_suffix, key, PREFIX, False, "aad-suffix")
    add(
        directory,
        "dropped-last-block",
        "one-full-block.ags1",
        HEADER + first,
        key,
        PREFIX,
        False,
        "file-length",
        file_length=len(HEADER + first + second),
    )
    return surface


def build_encryption():
    surface = Surface("encryption")

    def add(directory, case_id, key, prefix, length, clause):
        blocks = -(-length // BLOCK_LENGTH)
        surface.add_case(
            directory,
            case_id,
            True,
            {
                "key": hex_bytes(key),
                "aad_prefix": hex_bytes(prefix),
                "block_length": str(BLOCK_LENGTH),
                "plaintext": plaintext_rule(length),
            },
            {"header": hex_bytes(HEADER), "file_length": str(encrypted_length(length)), "block_count": blocks},
            clause,
        )

    for directory, id_prefix, key, name, prefix, length, _, clause in key_cases():
        add(directory, id_prefix + name, key, prefix, length, clause)
    key = bytes(range(16))
    for name, length, clause in (
        ("one-byte", 1, "no-padding"),
        ("one-full-block", BLOCK_LENGTH, "last-block"),
        ("partial-last-block", BLOCK_LENGTH + 1, "aad-suffix"),
    ):
        add("aes-128", name, key, PREFIX, length, clause)
    return surface


def build():
    out = {}
    for surface in (build_decryption(), build_encryption()):
        out.update(surface.outputs())
    return out


def committed_matches(path, data):
    target = ROOT / path
    if not target.is_file():
        return False
    if path.name == "cases.json":
        return json.loads(target.read_bytes()) == json.loads(data)
    return target.read_bytes() == data


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true", help="compare the committed files without writing")
    args = parser.parse_args()
    out = build()
    if args.check:
        problems = [f"differs: {path}" for path, data in sorted(out.items()) if not committed_matches(path, data)]
        committed = {p.relative_to(ROOT) for p in ROOT.glob("*/aes-*/*") if p.is_file()}
        problems += [f"unexpected: {path}" for path in sorted(committed - out.keys())]
        if problems:
            print("FAILED: GCM stream fixtures do not reproduce:", file=sys.stderr)
            for problem in problems:
                print(f"  {problem}", file=sys.stderr)
            return 1
        print(f"OK: {len(out)} GCM stream fixture files reproduce.")
        return 0
    for path, data in out.items():
        target = ROOT / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
    print(f"Wrote {len(out)} files. Run `make format` to format the cases.json files.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
