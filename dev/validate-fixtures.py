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
"""Validate conformance fixtures against schemas and surface-specific rules.

Each cases.json is validated against the base structural schema and its surface
schema, when present; case ids must be unique within a surface.
"""

import glob
import json
import math
import os
import re
import struct
import sys
import uuid
from datetime import date, datetime, time, timedelta, timezone
from decimal import Decimal

import jsonschema

HERE = os.path.dirname(os.path.abspath(__file__))
SCHEMA_DIR = os.path.join(HERE, "schema")


def _load_schema(name):
    with open(os.path.join(SCHEMA_DIR, name), encoding="utf-8") as fh:
        return json.load(fh)


def _rel(path):
    return path.replace(os.sep, "/")


def _is_types_surface(path):
    p = _rel(path)
    return "/table-spec/types/" in p or p.startswith("table-spec/types/")


def _is_partition_transforms_surface(path):
    p = _rel(path)
    return "/table-spec/partition-transforms/" in p or p.startswith(
        "table-spec/partition-transforms/"
    )


def _single_value_surface(path):
    p = "/" + _rel(path).lstrip("/")
    for kind in ("binary", "json"):
        if f"/table-spec/single-value-{kind}-serialization/" in p:
            return kind
    return None


IDENTITY_TYPES = {
    "unknown",
    "boolean",
    "int",
    "long",
    "float",
    "double",
    "decimal",
    "date",
    "time",
    "timestamp",
    "timestamptz",
    "timestamp_ns",
    "timestamptz_ns",
    "string",
    "uuid",
    "fixed",
    "binary",
}
BUCKET_TYPES = {
    "int",
    "long",
    "decimal",
    "date",
    "time",
    "timestamp",
    "timestamptz",
    "timestamp_ns",
    "timestamptz_ns",
    "string",
    "uuid",
    "fixed",
    "binary",
}
TRUNCATE_TYPES = {"int", "long", "decimal", "string", "binary"}
DATE_TRANSFORM_TYPES = {
    "date",
    "timestamp",
    "timestamptz",
    "timestamp_ns",
    "timestamptz_ns",
}
HOUR_TYPES = {"timestamp", "timestamptz", "timestamp_ns", "timestamptz_ns"}
VOID_TYPES = IDENTITY_TYPES | {"geometry", "geography"}


def _type_family(type_name):
    if not isinstance(type_name, str):
        return None
    if type_name.startswith("decimal("):
        return "decimal"
    if type_name.startswith("fixed["):
        return "fixed"
    if type_name.startswith("geometry("):
        return "geometry"
    if type_name.startswith("geography("):
        return "geography"
    return type_name


def _transform_family(transform):
    if not isinstance(transform, str):
        return None
    if transform.startswith("bucket["):
        return "bucket"
    if transform.startswith("truncate["):
        return "truncate"
    return transform


def _json_scalar_equal(left, right):
    return type(left) is type(right) and left == right


def _partition_transform_errors(path, doc, check_values=True):
    errors = []
    cases = doc.get("cases") if isinstance(doc, dict) else None
    if not isinstance(cases, list):
        return errors

    allowed_sources = {
        "identity": IDENTITY_TYPES,
        "bucket": BUCKET_TYPES,
        "truncate": TRUNCATE_TYPES,
        "year": DATE_TRANSFORM_TYPES,
        "month": DATE_TRANSFORM_TYPES,
        "day": DATE_TRANSFORM_TYPES,
        "hour": HOUR_TYPES,
        "void": VOID_TYPES,
    }

    for index, case in enumerate(cases):
        if not isinstance(case, dict):
            continue
        input_value = case.get("input")
        decoded = case.get("decoded")
        if not isinstance(input_value, dict) or not isinstance(decoded, dict):
            continue

        transform = input_value.get("transform")
        source_type = input_value.get("source_type")
        values = input_value.get("values")
        result_types = decoded.get("result_types")
        expected = decoded.get("values")
        transform_family = _transform_family(transform)
        source_family = _type_family(source_type)
        label = f"{path}: cases/{index}"

        permitted = allowed_sources.get(transform_family)
        if permitted is None:
            errors.append(f"{label}: unknown transform '{transform}'")
        elif source_family not in permitted:
            errors.append(
                f"{label}: transform '{transform}' does not support source type "
                f"'{source_type}'"
            )

        if isinstance(values, list) and isinstance(expected, list):
            if len(values) != len(expected):
                errors.append(
                    f"{label}: input.values and decoded.values must have equal lengths"
                )
            if None not in values:
                errors.append(f"{label}: input.values must include null")
            for value_index, (value, output) in enumerate(zip(values, expected)):
                if value is None and output is not None:
                    errors.append(
                        f"{label}: decoded.values/{value_index} must be null for a "
                        "null input"
                    )
                if transform_family == "void" and output is not None:
                    errors.append(
                        f"{label}: decoded.values/{value_index} must be null for void"
                    )
                if transform_family == "identity" and not _json_scalar_equal(
                    value, output
                ):
                    errors.append(
                        f"{label}: decoded.values/{value_index} must equal its "
                        "identity input"
                    )

        required_result_types = None
        if transform_family in {"bucket", "year", "month", "hour"}:
            required_result_types = {"int"}
        elif transform_family == "day":
            required_result_types = {"date"}
        elif transform_family in {"identity", "truncate"} and isinstance(
            source_type, str
        ):
            required_result_types = {source_type}
        elif transform_family == "void" and isinstance(source_type, str):
            required_result_types = {source_type, "int"}

        if (
            required_result_types is not None
            and isinstance(result_types, list)
            and all(isinstance(result_type, str) for result_type in result_types)
        ):
            if set(result_types) != required_result_types:
                errors.append(
                    f"{label}: decoded.result_types must be exactly "
                    f"{sorted(required_result_types)}"
                )

    if check_values and not errors:
        errors.extend(_computed_value_errors(path, doc))

    return errors


EPOCH = datetime(1970, 1, 1, tzinfo=timezone.utc)
TIMESTAMP = re.compile(
    r"^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.(\d{1,9}))?(Z|[+-]\d\d:\d\d)?$"
)
MASK = 0xFFFFFFFF


def murmur3_x86_32(data):
    """MurmurHash3 x86 32-bit with seed 0, returned as an unsigned integer."""
    h = 0
    for offset in range(0, len(data) // 4 * 4, 4):
        k = int.from_bytes(data[offset : offset + 4], "little")
        k = (k * 0xCC9E2D51) & MASK
        k = ((k << 15) | (k >> 17)) & MASK
        k = (k * 0x1B873593) & MASK
        h ^= k
        h = ((h << 13) | (h >> 19)) & MASK
        h = (h * 5 + 0xE6546B64) & MASK

    tail = data[len(data) // 4 * 4 :]
    if tail:
        k = int.from_bytes(tail, "little")
        k = (k * 0xCC9E2D51) & MASK
        k = ((k << 15) | (k >> 17)) & MASK
        k = (k * 0x1B873593) & MASK
        h ^= k

    h ^= len(data)
    h ^= h >> 16
    h = (h * 0x85EBCA6B) & MASK
    h ^= h >> 13
    h = (h * 0xC2B2AE35) & MASK
    return (h ^ (h >> 16)) & MASK


def epoch_nanos(value):
    """Exact nanoseconds from the Unix epoch; a value without a zone is read as UTC."""
    match = TIMESTAMP.fullmatch(value)
    if not match:
        raise ValueError(f"invalid timestamp: {value}")
    base, fraction, zone = match.groups()
    instant = datetime.fromisoformat(base + ("+00:00" if zone == "Z" else zone or ""))
    instant = instant.astimezone(timezone.utc) if zone else instant.replace(tzinfo=timezone.utc)
    delta = instant - EPOCH
    seconds = delta.days * 86400 + delta.seconds
    digits = (fraction or "").ljust(9, "0")
    return seconds * 1_000_000_000 + int(digits or "0")


def epoch_units(value, nanos=False):
    nanoseconds = epoch_nanos(value)
    if nanos and nanoseconds < 0 and nanoseconds % 1000:
        raise ValueError("negative nanoseconds between microseconds need a spec rounding rule")
    return nanoseconds // 1000


def decimal_bytes(value):
    decimal = Decimal(value)
    digits = decimal.as_tuple()
    unscaled = int("".join(map(str, digits.digits)))
    if digits.sign:
        unscaled = -unscaled
    length = 1
    while not -(1 << (length * 8 - 1)) <= unscaled < (1 << (length * 8 - 1)):
        length += 1
    return unscaled.to_bytes(length, "big", signed=True)


def parse_decimal(source_type, value):
    """Return (precision, scale, unscaled) for a scale-preserving decimal string."""
    precision, scale = map(
        int, re.fullmatch(r"decimal\((\d+), (\d+)\)", source_type).groups()
    )
    decimal_pattern = (
        r"-?(0|[1-9][0-9]*)"
        + (r"\.[0-9]{" + str(scale) + r"}" if scale else "")
    )
    if not isinstance(value, str) or not re.fullmatch(decimal_pattern, value):
        raise ValueError("decimal must be a scale-preserving string")
    decimal = Decimal(value)
    if len(decimal.as_tuple().digits) > precision:
        raise ValueError(f"decimal must fit precision {precision} and scale {scale}")
    return precision, scale, int(value.replace(".", ""))


def format_decimal(unscaled, scale):
    sign = "-" if unscaled < 0 else ""
    digits = str(abs(unscaled)).rjust(scale + 1, "0")
    if not scale:
        return sign + digits
    return f"{sign}{digits[:-scale]}.{digits[-scale:]}"


def encode_for_hash(source_type, value):
    if source_type == "int":
        if type(value) is not int or not -(1 << 31) <= value < (1 << 31):
            raise ValueError("int must be a 32-bit JSON integer")
        return struct.pack("<q", int(value))
    if source_type == "long":
        if not isinstance(value, str) or not re.fullmatch(r"-?(0|[1-9][0-9]*)", value):
            raise ValueError("long must be a decimal string")
        return struct.pack("<q", int(value))
    if source_type.startswith("decimal("):
        parse_decimal(source_type, value)
        return decimal_bytes(value)
    if source_type == "date":
        if not isinstance(value, str) or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", value):
            raise ValueError("date must use YYYY-MM-DD")
        days = (date.fromisoformat(value) - date(1970, 1, 1)).days
        return struct.pack("<q", days)
    if source_type == "time":
        if not isinstance(value, str) or not re.fullmatch(
            r"\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?", value
        ):
            raise ValueError("time must use ISO local time")
        clock = time.fromisoformat(value)
        micros = ((clock.hour * 60 + clock.minute) * 60 + clock.second) * 1_000_000
        return struct.pack("<q", micros + clock.microsecond)
    if source_type in ("timestamp", "timestamptz", "timestamp_ns", "timestamptz_ns"):
        if not isinstance(value, str):
            raise ValueError("timestamp must be an ISO string")
        match = TIMESTAMP.fullmatch(value)
        if not match or bool(match[3]) != source_type.startswith("timestamptz"):
            raise ValueError("timestamp zone must match source type")
        if match[2] and len(match[2]) > (9 if source_type.endswith("_ns") else 6):
            raise ValueError("timestamp exceeds source type precision")
        return struct.pack("<q", epoch_units(value, source_type.endswith("_ns")))
    if source_type == "string":
        if not isinstance(value, str):
            raise ValueError("string must be a JSON string")
        return value.encode("utf-8")
    if source_type == "uuid":
        if not isinstance(value, str):
            raise ValueError("uuid must be canonical lowercase text")
        parsed = uuid.UUID(value)
        if str(parsed) != value:
            raise ValueError("uuid must be canonical lowercase text")
        return parsed.bytes
    if source_type == "binary" or source_type.startswith("fixed["):
        if not isinstance(value, str) or not re.fullmatch(r"(?:[0-9A-F]{2})*", value):
            raise ValueError("binary must be uppercase hexadecimal bytes")
        if source_type.startswith("fixed[") and len(value) != 2 * int(
            source_type[6:-1]
        ):
            raise ValueError("fixed value must match its declared byte length")
        return bytes.fromhex(value)
    raise ValueError(f"unsupported bucket source type: {source_type}")


def check_appendix_b_vectors():
    vectors = (
        (struct.pack("<q", 34), 2017239379),
        (struct.pack("<q", 17486), -653330422 & MASK),
        (b"iceberg", 1210000089),
    )
    for data, expected_hash in vectors:
        if murmur3_x86_32(data) != expected_hash:
            raise AssertionError("Murmur3 does not reproduce an Appendix B vector")


def bucket_value(count, source_type, value):
    return (murmur3_x86_32(encode_for_hash(source_type, value)) & 0x7FFFFFFF) % count


def truncate_value(width, source_type, value):
    """Truncate Transform Details; remainders are positive, as Python's % is for W > 0."""
    if source_type in ("int", "long"):
        if source_type == "int":
            if type(value) is not int or not -(1 << 31) <= value < (1 << 31):
                raise ValueError("int must be a 32-bit JSON integer")
            number, bits = value, 32
        else:
            if not isinstance(value, str) or not re.fullmatch(r"-?(0|[1-9][0-9]*)", value):
                raise ValueError("long must be a decimal string")
            number, bits = int(value), 64
            if not -(1 << 63) <= number < (1 << 63):
                raise ValueError("long must fit 64 bits")
        truncated = number - number % width
        if truncated < -(1 << (bits - 1)):
            raise ValueError("the specification does not settle integer overflow")
        return truncated if source_type == "int" else str(truncated)
    if source_type.startswith("decimal("):
        precision, scale, unscaled = parse_decimal(source_type, value)
        truncated = unscaled - unscaled % width
        if len(str(abs(truncated))) > precision:
            raise ValueError("the specification does not settle decimal overflow")
        return format_decimal(truncated, scale)
    if source_type == "string":
        if not isinstance(value, str):
            raise ValueError("string must be a JSON string")
        if any(0xD800 <= ord(char) <= 0xDFFF for char in value):
            raise ValueError("string must hold Unicode scalar values")
        return value[:width]
    if source_type == "binary":
        if not isinstance(value, str) or not re.fullmatch(r"(?:[0-9A-F]{2})*", value):
            raise ValueError("binary must be uppercase hexadecimal bytes")
        return value[: 2 * width]
    raise ValueError(f"unsupported truncate source type: {source_type}")


def temporal_value(transform, source_type, value):
    """year, month, day, and hour as ordinals from the Unix epoch, rounded down."""
    if not isinstance(value, str):
        raise ValueError(f"{source_type} must be an ISO string")
    if source_type == "date":
        if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", value):
            raise ValueError("date must use YYYY-MM-DD")
        day = date.fromisoformat(value)
        hours = None
    else:
        match = TIMESTAMP.fullmatch(value)
        if not match or bool(match[3]) != source_type.startswith("timestamptz"):
            raise ValueError("timestamp zone must match source type")
        if match[2] and len(match[2]) > (9 if source_type.endswith("_ns") else 6):
            raise ValueError("timestamp exceeds source type precision")
        # Floor division is unambiguous for hour and day; epoch_units refuses the
        # same negative sub-microsecond input for bucket, where the spec does not
        # say how to round to microseconds before hashing.
        nanoseconds = epoch_nanos(value)
        hours = nanoseconds // 3_600_000_000_000
        day = date(1970, 1, 1) + timedelta(days=nanoseconds // 86_400_000_000_000)
    if transform == "year":
        return day.year - 1970
    if transform == "month":
        return (day.year - 1970) * 12 + day.month - 1
    if transform == "day":
        return day.isoformat()
    if transform == "hour" and hours is not None:
        return hours
    raise ValueError(f"unsupported {transform} source type: {source_type}")


UNCHECKED = object()


def expected_value(transform, source_type, value):
    """Recompute a transform result from the spec, or UNCHECKED for a transform not recomputed."""
    bucket = re.fullmatch(r"bucket\[([1-9][0-9]*)\]", transform)
    truncate = re.fullmatch(r"truncate\[([1-9][0-9]*)\]", transform)
    if _transform_family(transform) not in ("bucket", "truncate", "year", "month", "day", "hour"):
        return UNCHECKED
    if not (bucket or truncate or transform in ("year", "month", "day", "hour")):
        raise ValueError(f"malformed transform {json.dumps(transform)}")
    if value is None:
        return None
    if bucket:
        return bucket_value(int(bucket[1]), source_type, value)
    if truncate:
        return truncate_value(int(truncate[1]), source_type, value)
    return temporal_value(transform, source_type, value)


def _computed_value_errors(path, doc):
    check_appendix_b_vectors()

    errors = []
    for case_index, case in enumerate(doc["cases"]):
        transform = case["input"]["transform"]
        source_type = case["input"]["source_type"]
        values = case["input"]["values"]
        expected = case["decoded"]["values"]
        for index, (value, wanted) in enumerate(zip(values, expected)):
            try:
                actual = expected_value(transform, source_type, value)
            except (TypeError, ValueError, OverflowError, UnicodeError, struct.error) as exc:
                errors.append(f"{path}: cases/{case_index}/input/values/{index}: {exc}")
                continue
            if actual is UNCHECKED:
                break
            if not _json_scalar_equal(actual, wanted):
                errors.append(
                    f"{path}: cases/{case_index}/decoded/values/{index}: "
                    f"expected {json.dumps(actual)}, found {json.dumps(wanted)}"
                )
    return errors


TIMESTAMP_ZONE = re.compile(r"(Z|[+-]\d\d:\d\d)(?![\s\S])")
UUID_TEXT = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
SCIENTIFIC = re.compile(r"-?[0-9]+[Ee][+-]?\d+")


def _single_value_number(type_name, value):
    """float and double: reject NaN, +/-infinity, -0.0, and booleans."""
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ValueError(f"{type_name} must be a JSON number")
    number = float(value)
    if math.isnan(number) or math.isinf(number):
        raise ValueError(f"{type_name} must not be NaN or infinity")
    if number == 0.0 and math.copysign(1.0, number) < 0:
        raise ValueError(f"{type_name} must not be negative zero")
    return number


def single_value_bytes(type_name, value):
    """Recompute Appendix D binary single-value serialization bytes (uppercase hex)."""
    if not isinstance(type_name, str):
        raise ValueError("binary type must be a string")
    if type_name == "boolean":
        raise ValueError("boolean encode(true) is any non-zero byte, so it is not recomputed")
    if type_name == "int":
        if type(value) is not int or not -(1 << 31) <= value < (1 << 31):
            raise ValueError("int must be a 32-bit JSON integer")
        return struct.pack("<i", value).hex().upper()
    if type_name == "long":
        if not isinstance(value, str) or not re.fullmatch(r"-?(0|[1-9][0-9]*)", value):
            raise ValueError("long must be a decimal string")
        number = int(value)
        if not -(1 << 63) <= number < (1 << 63):
            raise ValueError("long must fit 64 bits")
        return struct.pack("<q", number).hex().upper()
    if type_name in ("float", "double"):
        number = _single_value_number(type_name, value)
        packed = struct.pack("<f" if type_name == "float" else "<d", number)
        # Compare with the original value: an integer literal rounded by float() must not pass.
        if struct.unpack("<f" if type_name == "float" else "<d", packed)[0] != value:
            raise ValueError(f"{type_name} value does not round-trip")
        return packed.hex().upper()
    if type_name == "date":
        if not isinstance(value, str) or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", value):
            raise ValueError("date must use YYYY-MM-DD")
        try:
            days = (date.fromisoformat(value) - date(1970, 1, 1)).days
        except ValueError as exc:
            raise ValueError("date must be a valid calendar date") from exc
        if not -(1 << 31) <= days < (1 << 31):
            raise ValueError("date must fit 32 bits")
        return struct.pack("<i", days).hex().upper()
    if type_name == "time":
        if not isinstance(value, str) or not re.fullmatch(
            r"\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?", value
        ):
            raise ValueError("time must use ISO local time")
        clock = time.fromisoformat(value)
        micros = ((clock.hour * 60 + clock.minute) * 60 + clock.second) * 1_000_000
        return struct.pack("<q", micros + clock.microsecond).hex().upper()
    if type_name in ("timestamp", "timestamptz", "timestamp_ns", "timestamptz_ns"):
        if not isinstance(value, str):
            raise ValueError("timestamp must be an ISO string")
        match = TIMESTAMP.fullmatch(value)
        if not match or bool(match[3]) != type_name.startswith("timestamptz"):
            raise ValueError("timestamp zone must match source type")
        if match[2] and len(match[2]) > (9 if type_name.endswith("_ns") else 6):
            raise ValueError("timestamp exceeds source type precision")
        # Nanosecond values are stored unrounded, so epoch_units' microsecond
        # truncation rule does not apply; epoch_nanos is exact.
        units = epoch_nanos(value) if type_name.endswith("_ns") else epoch_units(value)
        if not -(1 << 63) <= units < (1 << 63):
            raise ValueError(f"{type_name} value does not fit an 8-byte long")
        return struct.pack("<q", units).hex().upper()
    if type_name == "string":
        if not isinstance(value, str):
            raise ValueError("string must be a JSON string")
        return value.encode("utf-8").hex().upper()
    if type_name == "uuid":
        if not isinstance(value, str) or not UUID_TEXT.fullmatch(value):
            raise ValueError("uuid must be canonical lowercase text")
        return uuid.UUID(value).bytes.hex().upper()
    if type_name == "binary" or type_name.startswith("fixed["):
        if not isinstance(value, str) or not re.fullmatch(r"(?:[0-9A-F]{2})*", value):
            raise ValueError("binary must be uppercase hexadecimal bytes")
        if type_name.startswith("fixed[") and len(value) != 2 * int(type_name[6:-1]):
            raise ValueError("fixed value must match its declared byte length")
        return bytes.fromhex(value).hex().upper()
    if type_name.startswith("decimal("):
        if not isinstance(value, str):
            raise ValueError("decimal must be a scale-preserving string")
        parse_decimal(type_name, value)
        return decimal_bytes(value).hex().upper()
    raise ValueError(f"unsupported single-value type: {type_name!r}")


def _json_must_violation(type_name, parsed):
    """Return a message when parsed JSON violates a must at this node or any typed child."""
    if isinstance(type_name, dict):
        family = type_name.get("type")
        children = []
        if family == "struct" and isinstance(parsed, dict) and isinstance(type_name.get("fields"), list):
            types = {str(f.get("id")): f.get("type") for f in type_name["fields"] if isinstance(f, dict)}
            children = [(types[key], value) for key, value in parsed.items() if key in types]
        elif family == "list" and isinstance(parsed, list):
            children = [(type_name.get("element"), value) for value in parsed]
        elif family == "map" and isinstance(parsed, dict):
            keys, values = parsed.get("keys"), parsed.get("values")
            if isinstance(keys, list) and isinstance(values, list):
                children = [(type_name.get("key"), key) for key in keys]
                children += [(type_name.get("value"), value) for value in values]
        for child_type, child in children:
            violation = _json_must_violation(child_type, child)
            if violation is not None:
                return violation
        return None
    if type_name in ("timestamp", "timestamp_ns"):
        if isinstance(parsed, str) and TIMESTAMP_ZONE.search(parsed):
            return f"{type_name} must not include a zone offset"
    if type_name in ("timestamptz", "timestamptz_ns"):
        # Z is neither valid nor rejectable (README, left out on purpose), so only a
        # missing offset or a non-UTC offset is a violation; null children are skipped.
        if isinstance(parsed, str):
            zone = TIMESTAMP_ZONE.search(parsed)
            if zone is None or zone.group(1) not in ("Z", "+00:00"):
                return f"{type_name} must include a zone offset and it must be '+00:00'"
    if isinstance(type_name, str) and type_name.startswith("decimal("):
        match = re.fullmatch(r"decimal\((\d+), (-?\d+)\)", type_name)
        if match is None:
            return None  # the schema reports a malformed type string
        scale = int(match.group(2))
        if scale < 0:
            if not isinstance(parsed, str) or not SCIENTIFIC.fullmatch(parsed):
                return "a negative-scale decimal must use scientific notation"
            exponent = re.split("[Ee]", parsed)[1]
            if int(exponent) != -scale:
                return "the exponent must equal the negated scale"
    return None


def _json_single_value(type_name, parsed):
    """Map parsed JSON to the language-neutral decoded value for the type."""
    if parsed is None:
        raise ValueError("null is not part of the JSON single-value serialization")
    if isinstance(type_name, dict):
        family = type_name.get("type")
        if family == "struct":
            if not isinstance(parsed, dict):
                raise ValueError("a struct must be a JSON object keyed by field ID")
            fields = {str(field["id"]): field["type"] for field in type_name["fields"]}
            if set(parsed) != set(fields):
                raise ValueError("struct keys must be the field IDs")
            return {
                key: _json_single_value(fields[key], value)
                for key, value in parsed.items()
            }
        if family == "list":
            if not isinstance(parsed, list):
                raise ValueError("a list must be a JSON array")
            return [_json_single_value(type_name["element"], value) for value in parsed]
        if family == "map":
            if not isinstance(parsed, dict) or set(parsed) != {"keys", "values"}:
                raise ValueError("a map must be a JSON object with keys and values arrays")
            if not isinstance(parsed["keys"], list) or not isinstance(parsed["values"], list):
                raise ValueError("map keys and values must be arrays")
            if len(parsed["keys"]) != len(parsed["values"]):
                raise ValueError("map keys and values must have equal lengths")
            return {
                "keys": [
                    _json_single_value(type_name["key"], key) for key in parsed["keys"]
                ],
                "values": [
                    _json_single_value(type_name["value"], value)
                    for value in parsed["values"]
                ],
            }
        raise ValueError(f"unsupported single-value type: {type_name!r}")
    if type_name == "boolean":
        if not isinstance(parsed, bool):
            raise ValueError("boolean must be a JSON boolean")
        return parsed
    if type_name == "int":
        if type(parsed) is not int:
            raise ValueError("int must be a JSON integer")
        if not -(1 << 31) <= parsed < (1 << 31):
            raise ValueError("int must fit 32 bits")
        return parsed
    if type_name == "long":
        if type(parsed) is not int:
            raise ValueError("long must be a JSON integer")
        if not -(1 << 63) <= parsed < (1 << 63):
            raise ValueError("long must fit 64 bits")
        return str(parsed)
    if type_name == "float":
        number = _single_value_number(type_name, parsed)
        try:
            # A float is binary32: round through it, so 1.00000001 reads as 1.0 and 1e39 is rejected.
            rounded = struct.unpack("<f", struct.pack("<f", number))[0]
            return _single_value_number(type_name, rounded)
        except OverflowError as exc:
            raise ValueError("float must fit binary32") from exc
    if type_name == "double":
        return _single_value_number(type_name, parsed)
    if type_name == "uuid":
        if not isinstance(parsed, str) or not UUID_TEXT.fullmatch(parsed):
            raise ValueError("uuid must be canonical lowercase text")
        return parsed
    if type_name == "binary" or type_name.startswith("fixed["):
        if not isinstance(parsed, str) or not re.fullmatch(r"(?:[0-9a-f]{2})*", parsed):
            raise ValueError("binary must be a hexadecimal string")
        if type_name.startswith("fixed[") and len(parsed) != 2 * int(type_name[6:-1]):
            raise ValueError("fixed value must match its declared byte length")
        return parsed.upper()
    if type_name.startswith("decimal("):
        if not isinstance(parsed, str):
            raise ValueError("decimal must be a JSON string")
        match = re.fullmatch(r"decimal\(\d+, (-?\d+)\)", type_name)
        if match is None:
            raise ValueError(f"unsupported decimal type: {type_name!r}")
        if int(match.group(1)) >= 0:
            parse_decimal(type_name, parsed)
            return parsed
        if not SCIENTIFIC.fullmatch(parsed):
            return parsed  # the must check reports the notation
        precision = int(re.match(r"decimal\((\d+)", type_name).group(1))
        mantissa, exponent = re.split("[Ee]", parsed)
        if len(Decimal(mantissa).as_tuple().digits) > precision:
            raise ValueError(f"decimal must fit precision {precision}")
        return f"{int(mantissa)}E{int(exponent):+d}"
    if type_name in (
        "date",
        "time",
        "timestamp",
        "timestamptz",
        "timestamp_ns",
        "timestamptz_ns",
        "string",
    ):
        if not isinstance(parsed, str):
            raise ValueError(f"{type_name} must be a JSON string")
        if type_name == "string":
            return parsed
        if type_name in ("timestamptz", "timestamptz_ns"):
            if parsed.endswith("Z"):
                raise ValueError(f"{type_name} with a Z suffix is not settled; use +00:00")
            if parsed.endswith("+00:00"):
                # Decoded zoned timestamps use Z in both directories; the JSON offset is +00:00.
                parsed = parsed[: -len("+00:00")] + "Z"
        # The binary parser's calendar, time-of-day, zone and precision checks apply to JSON text too.
        single_value_bytes(type_name, parsed)
        return parsed
    raise ValueError(f"unsupported single-value type: {type_name!r}")


def _same_map(type_name, left, right):
    """Maps are equal when their (key, value) entries match as a multiset, so order is not significant."""
    def entries(value):
        if not isinstance(value, dict) or set(value) != {"keys", "values"}:
            return None
        keys, values = value["keys"], value["values"]
        if not isinstance(keys, list) or not isinstance(values, list) or len(keys) != len(values):
            return None
        return list(zip(keys, values))

    left_entries, right_entries = entries(left), entries(right)
    if left_entries is None or right_entries is None or len(left_entries) != len(right_entries):
        return False
    for key, value in left_entries:
        for index, (other_key, other_value) in enumerate(right_entries):
            if _same_decoded(key, other_key, type_name["key"]) and _same_decoded(
                value, other_value, type_name["value"]
            ):
                del right_entries[index]
                break
        else:
            return False
    return True


def _same_decoded(left, right, type_name=None):
    """Recursive equality preserving JSON scalar types and the sign of zero."""
    family = type_name.get("type") if isinstance(type_name, dict) else None
    if family == "map":
        return _same_map(type_name, left, right)
    if isinstance(left, bool) or isinstance(right, bool):
        return isinstance(left, bool) and isinstance(right, bool) and left == right
    if isinstance(left, dict) or isinstance(right, dict):
        if not (isinstance(left, dict) and isinstance(right, dict) and left.keys() == right.keys()):
            return False
        field_types = {}
        if family == "struct":
            field_types = {str(field["id"]): field["type"] for field in type_name["fields"]}
        return all(_same_decoded(left[key], right[key], field_types.get(key)) for key in left)
    if isinstance(left, list) or isinstance(right, list):
        element_type = type_name.get("element") if family == "list" else None
        return (
            isinstance(left, list)
            and isinstance(right, list)
            and len(left) == len(right)
            and all(_same_decoded(a, b, element_type) for a, b in zip(left, right))
        )
    if type_name in ("float", "double") and all(
        type(value) in (int, float) for value in (left, right)
    ):
        return left == right and math.copysign(1.0, left) == math.copysign(1.0, right)
    if type(left) is not type(right):
        return False
    if isinstance(left, float) and left == 0.0 and right == 0.0:
        return math.copysign(1.0, left) == math.copysign(1.0, right)
    return left == right


def _single_value_errors(path, doc, binary_dir, check_values=True):
    errors = []
    cases = doc.get("cases") if isinstance(doc, dict) else None
    if not isinstance(cases, list):
        return errors

    for index, case in enumerate(cases):
        if not isinstance(case, dict):
            continue
        label = f"{path}: cases/{index}"
        input_value = case.get("input")
        if not isinstance(input_value, dict):
            continue
        type_name = input_value.get("type")
        valid = case.get("valid")

        if binary_dir:
            if not isinstance(type_name, str):
                errors.append(f"{label}: input/type: binary type must be a string")
                continue
            if valid is not True:
                errors.append(f"{label}: binary cases must assert a valid serialization")
                continue
            bytes_hex = input_value.get("bytes")
            if not isinstance(bytes_hex, str):
                errors.append(f"{label}: input/bytes: a binary case must assert input.bytes")
                continue
            if isinstance(type_name, str) and re.fullmatch(r"decimal\(\d+, -\d+\)", type_name):
                errors.append(
                    f"{label}: input/type: binary decimal with a negative scale is unsupported"
                )
                continue
            decoded = case.get("decoded")
            if not isinstance(decoded, dict) or "value" not in decoded:
                continue
            value = decoded["value"]
            if type_name == "boolean":
                if not isinstance(value, bool):
                    errors.append(f"{label}: decoded/value: boolean must be a JSON boolean")
                    continue
                # bytes.fromhex skips whitespace, so the hex shape is checked here.
                if not re.fullmatch(r"(?:[0-9A-F]{2})*", bytes_hex):
                    errors.append(
                        f"{label}: input/bytes: boolean bytes must be uppercase hexadecimal"
                    )
                    continue
                raw = bytes.fromhex(bytes_hex)
                if len(raw) != 1:
                    errors.append(f"{label}: input/bytes: boolean must be exactly one byte")
                    continue
                if (raw[0] != 0) != value:
                    errors.append(
                        f"{label}: input/bytes: 0x00 decodes to false and a non-zero "
                        "byte to true"
                    )
                continue
            if check_values:
                try:
                    expected = single_value_bytes(type_name, value)
                except (
                    TypeError,
                    ValueError,
                    OverflowError,
                    UnicodeError,
                    struct.error,
                ) as exc:
                    errors.append(f"{label}: decoded/value: {exc}")
                    continue
                if expected != bytes_hex:
                    errors.append(
                        f"{label}: input/bytes: expected {json.dumps(expected)}, "
                        f"found {json.dumps(bytes_hex)}"
                    )
            continue

        text = input_value.get("json")
        if not isinstance(text, str):
            errors.append(f"{label}: input/json: a json case must assert input.json")
            continue
        try:
            parsed = json.loads(text)
        except ValueError as exc:
            errors.append(f"{label}: input/json: {exc}")
            continue
        violation = _json_must_violation(type_name, parsed)
        if valid is False:
            if violation is None:
                errors.append(
                    f"{label}: rejection is not required by a must clause of the JSON table"
                )
            continue
        if violation is not None:
            errors.append(f"{label}: input/json: {violation}")
        decoded = case.get("decoded")
        if not isinstance(decoded, dict) or "value" not in decoded or not check_values:
            continue
        try:
            expected = _json_single_value(type_name, parsed)
        except (
            TypeError,
            ValueError,
            OverflowError,
            UnicodeError,
            struct.error,
        ) as exc:
            errors.append(f"{label}: decoded/value: {exc}")
            continue
        if not _same_decoded(expected, decoded["value"], type_name):
            errors.append(
                f"{label}: decoded/value: expected {json.dumps(expected)}, "
                f"found {json.dumps(decoded['value'])}"
            )
    return errors


def main():
    root = sys.argv[1] if len(sys.argv) > 1 else "."
    base_validator = jsonschema.Draft202012Validator(_load_schema("cases.base.schema.json"))
    types_validator = jsonschema.Draft202012Validator(_load_schema("cases.types.schema.json"))
    partition_transforms_validator = jsonschema.Draft202012Validator(
        _load_schema("cases.partition-transforms.schema.json")
    )
    single_value_validators = {
        "binary": jsonschema.Draft202012Validator(
            _load_schema("cases.single-value-binary-serialization.schema.json")
        ),
        "json": jsonschema.Draft202012Validator(
            _load_schema("cases.single-value-serialization.schema.json")
        ),
    }

    files = sorted(glob.glob(f"{root}/table-spec/**/cases.json", recursive=True))
    if not files:
        print("no cases.json files found", file=sys.stderr)
        return 1

    errors = []
    seen_ids = {}
    total = 0
    for path in files:
        try:
            with open(path, encoding="utf-8") as fh:
                doc = json.load(fh)
        except json.JSONDecodeError as e:
            errors.append(f"{path}: invalid JSON: {e}")
            continue

        file_error_count = len(errors)
        validators = [base_validator]
        if _is_types_surface(path):
            validators.append(types_validator)
        if _is_partition_transforms_surface(path):
            validators.append(partition_transforms_validator)
        single_value_surface = _single_value_surface(path)
        if single_value_surface:
            validators.append(single_value_validators[single_value_surface])
        for validator in validators:
            for err in sorted(validator.iter_errors(doc), key=str):
                where = "/".join(str(p) for p in err.absolute_path) or "(root)"
                errors.append(f"{path}: {where}: {err.message}")

        if _is_partition_transforms_surface(path):
            errors.extend(
                _partition_transform_errors(
                    path, doc, check_values=len(errors) == file_error_count
                )
            )
        if single_value_surface:
            errors.extend(
                _single_value_errors(
                    path, doc, single_value_surface == "binary",
                    check_values=len(errors) == file_error_count,
                )
            )

        cases = doc.get("cases") if isinstance(doc, dict) else None
        if isinstance(cases, list):
            # ids are unique per surface (the top-level dir under table-spec), so a
            # future surface may reuse names like int/string/timestamp.
            parts = _rel(os.path.relpath(path, root)).split("/")
            surface = parts[parts.index("table-spec") + 1] if "table-spec" in parts and parts.index("table-spec") + 1 < len(parts) else parts[0]
            for i, case in enumerate(cases):
                if isinstance(case, dict) and isinstance(case.get("id"), str) and case["id"]:
                    cid = case["id"]
                    key = (surface, cid)
                    if key in seen_ids:
                        errors.append(f"{path}[{i}]: duplicate id '{cid}' in surface '{surface}' (first seen at {seen_ids[key]})")
                    else:
                        seen_ids[key] = f"{path}[{i}]"
            total += len(cases)
            print(f"  {path}: {len(cases)} cases")

    if errors:
        print(f"\nFAILED: {len(errors)} problem(s) in {len(files)} file(s):", file=sys.stderr)
        for e in errors:
            print(f"  {e}", file=sys.stderr)
        return 1

    print(f"\nOK: {total} cases across {len(files)} file(s), {len(seen_ids)} unique ids.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
