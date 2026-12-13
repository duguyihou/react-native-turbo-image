#!/usr/bin/env python3
"""Checks the Kotlin enums agree with the core's values pinned in JNI.

Enums cross JNI as plain ints. `TurboImageJni.cpp` static_asserts each C++
value against a literal, so the compiler catches a renumbered C++ value.
Nothing compiled ties those literals to the Kotlin side, so this script
reads both and compares them: every pinned member must exist in Kotlin with
the same value, and Kotlin must have no member the C++ side lacks.

Usage: python3 scripts/check-jni-abi.py
Exit: 1 on any mismatch.
"""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ANDROID = ROOT / "packages/react-native-turbo-image/android/src/main"
JNI = ANDROID / "cpp/TurboImageJni.cpp"
KOTLIN = ANDROID / "java/com/turboimage/core"


def upper_snake(name: str) -> str:
    return re.sub(r"(?<!^)(?=[A-Z])", "_", name).upper()


def kotlin_enum(file: str, name: str, by_position: bool) -> dict[str, int]:
    """Members of `enum class <name>`, by `(n)` value or by position."""
    text = (KOTLIN / file).read_text()
    match = re.search(rf"enum class {name}\b[^{{]*\{{(.*?)(?:;|\}})", text, re.S)
    if match is None:
        sys.exit(f"FAIL no `enum class {name}` in {file}")
    entries = re.findall(r"^\s*([A-Z][A-Z0-9_]*)\s*(?:\((\d+)\))?\s*,?\s*$", match.group(1), re.M)
    return {
        member: position if by_position else int(value)
        for position, (member, value) in enumerate(entries)
    }


def kotlin_decode_kinds() -> dict[str, int]:
    """`DecodeSize::Kind` crosses as `DECODE_<KIND>` constants.

    `Original` (0) has no constant: `ImageRequest.kt` maps any other value to
    `DecodeSize.Original`, so it is listed here by hand.
    """
    text = (KOTLIN / "ImageRequest.kt").read_text()
    kinds = {
        member: int(value)
        for member, value in re.findall(r"const val DECODE_([A-Z_]+) = (\d+)", text)
    }
    return {"ORIGINAL": 0, **kinds}


# C++ enum (as written after `turboimage::`) -> the Kotlin members mirroring it.
KOTLIN_MIRRORS = {
    "CachePolicy": lambda: kotlin_enum("ImageRequest.kt", "CachePolicy", False),
    "ResizeMode": lambda: kotlin_enum("ImageRequest.kt", "ResizeMode", False),
    "LoadErrorCode": lambda: kotlin_enum("ImageRequest.kt", "LoadErrorCode", False),
    "DecodeSize::Kind": kotlin_decode_kinds,
    "PlaceholderKind": lambda: kotlin_enum("ViewLifecycle.kt", "PlaceholderKind", False),
    # `Effect.Kind` is decoded by position, so its order is the ABI.
    "LifecycleEffect::Kind": lambda: kotlin_enum("ViewLifecycle.kt", "Kind", True),
}

pinned: dict[str, dict[str, int]] = {}
for enum, member, value in re.findall(
    r"TI_ASSERT_ABI\(turboimage::([\w:]+)::(\w+), (\d+)\)", JNI.read_text()
):
    pinned.setdefault(enum, {})[upper_snake(member)] = int(value)

failures = 0
for enum in sorted(pinned.keys() | KOTLIN_MIRRORS.keys()):
    if enum not in KOTLIN_MIRRORS:
        print(f"FAIL {enum}: pinned in TurboImageJni.cpp, but this script has no Kotlin mirror for it")
        failures += 1
        continue
    if enum not in pinned:
        print(f"FAIL {enum}: no TI_ASSERT_ABI in TurboImageJni.cpp")
        failures += 1
        continue
    kotlin = KOTLIN_MIRRORS[enum]()
    if kotlin == pinned[enum]:
        print(f"ok   {enum} ({len(kotlin)} members)")
        continue
    failures += 1
    for member in sorted(pinned[enum].keys() | kotlin.keys()):
        cpp_value, kotlin_value = pinned[enum].get(member), kotlin.get(member)
        if cpp_value != kotlin_value:
            print(
                f"FAIL {enum}::{member}: C++ {'missing' if cpp_value is None else cpp_value},"
                f" Kotlin {'missing' if kotlin_value is None else kotlin_value}"
            )

sys.exit(1 if failures else 0)
