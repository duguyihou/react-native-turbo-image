// Checks the Kotlin enums agree with the core's values pinned in JNI.
//
// Enums cross JNI as plain ints. `TurboImageJni.cpp` static_asserts each C++
// value against a literal, so the compiler catches a renumbered C++ value.
// Nothing compiled ties those literals to the Kotlin side, so this script
// reads both and compares them: every pinned member must exist in Kotlin with
// the same value, and Kotlin must have no member the C++ side lacks.
//
// Usage: bun scripts/check-jni-abi.ts
// Exit: 1 on any mismatch.

import { readFileSync } from 'node:fs';
import { join } from 'node:path';

const android = join(import.meta.dirname, '../packages/react-native-turbo-image/android/src/main');
const jni = join(android, 'cpp/TurboImageJni.cpp');
const kotlinDir = join(android, 'java/com/turboimage/core');

type Members = Map<string, number>;

const upperSnake = (name: string) => name.replace(/(?<!^)(?=[A-Z])/g, '_').toUpperCase();

// Members of `enum class <name>`, by `(n)` value or by position.
function kotlinEnum(file: string, name: string, byPosition: boolean): Members {
  const text = readFileSync(join(kotlinDir, file), 'utf8');
  const body = new RegExp(`enum class ${name}\\b[^{]*\\{([\\s\\S]*?)(?:;|\\})`).exec(text)?.[1];
  if (body === undefined) {
    console.log(`FAIL no \`enum class ${name}\` in ${file}`);
    process.exit(1);
  }
  const entries = [...body.matchAll(/^\s*([A-Z][A-Z0-9_]*)\s*(?:\((\d+)\))?\s*,?\s*$/gm)];
  return new Map(
    entries.map(([, member, value], position) => [member, byPosition ? position : Number(value)])
  );
}

// `DecodeSize::Kind` crosses as `DECODE_<KIND>` constants. `Original` (0) has
// no constant: `ImageRequest.kt` maps any other value to
// `DecodeSize.Original`, so it is listed here by hand.
function kotlinDecodeKinds(): Members {
  const text = readFileSync(join(kotlinDir, 'ImageRequest.kt'), 'utf8');
  const kinds: Members = new Map([['ORIGINAL', 0]]);
  for (const [, member, value] of text.matchAll(/const val DECODE_([A-Z_]+) = (\d+)/g)) {
    kinds.set(member, Number(value));
  }
  return kinds;
}

// C++ enum (as written after `turboimage::`) -> the Kotlin members mirroring it.
const kotlinMirrors: Record<string, () => Members> = {
  CachePolicy: () => kotlinEnum('ImageRequest.kt', 'CachePolicy', false),
  ResizeMode: () => kotlinEnum('ImageRequest.kt', 'ResizeMode', false),
  LoadErrorCode: () => kotlinEnum('ImageRequest.kt', 'LoadErrorCode', false),
  'DecodeSize::Kind': kotlinDecodeKinds,
  PlaceholderKind: () => kotlinEnum('ViewLifecycle.kt', 'PlaceholderKind', false),
  // `Effect.Kind` is decoded by position, so its order is the ABI.
  'LifecycleEffect::Kind': () => kotlinEnum('ViewLifecycle.kt', 'Kind', true),
};

const pinned = new Map<string, Members>();
for (const [, cppEnum, member, value] of readFileSync(jni, 'utf8').matchAll(
  /TI_ASSERT_ABI\(turboimage::([\w:]+)::(\w+), (\d+)\)/g
)) {
  const members = pinned.get(cppEnum) ?? new Map();
  members.set(upperSnake(member), Number(value));
  pinned.set(cppEnum, members);
}

const show = (value: number | undefined) => (value === undefined ? 'missing' : String(value));

let failures = 0;
for (const cppEnum of [...new Set([...pinned.keys(), ...Object.keys(kotlinMirrors)])].toSorted()) {
  const mirror = kotlinMirrors[cppEnum];
  const cpp = pinned.get(cppEnum);
  if (mirror === undefined) {
    console.log(
      `FAIL ${cppEnum}: pinned in TurboImageJni.cpp, but this script has no Kotlin mirror for it`
    );
    failures += 1;
    continue;
  }
  if (cpp === undefined) {
    console.log(`FAIL ${cppEnum}: no TI_ASSERT_ABI in TurboImageJni.cpp`);
    failures += 1;
    continue;
  }
  const kotlin = mirror();
  const members = [...new Set([...cpp.keys(), ...kotlin.keys()])].toSorted();
  const differing = members.filter((member) => cpp.get(member) !== kotlin.get(member));
  if (differing.length === 0) {
    console.log(`ok   ${cppEnum} (${kotlin.size} members)`);
    continue;
  }
  failures += 1;
  for (const member of differing) {
    console.log(
      `FAIL ${cppEnum}::${member}: C++ ${show(cpp.get(member))}, Kotlin ${show(kotlin.get(member))}`
    );
  }
}

process.exit(failures > 0 ? 1 : 0);
