#!/usr/bin/env bash
# Copies the workspace to tmp/eval-rn-<version>/ and moves it to another
# React Native version, without touching the real pins (RFC rule 8). From
# that version's app template it takes the RN-family package versions, NDK
# and Kotlin (never below 2.3, for Coil), and MainActivity.kt, then runs
# `bun install`. Building and testing are left to the caller.
#
# Usage: scripts/eval-rn-version.sh <react-native-version>
# Prints the prepared directory on the last stdout line. Exit: 2 on bad usage.

set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 <react-native-version>" >&2
  exit 2
fi
rn_version="$1"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
v2_root="$(cd "${script_dir}/.." && pwd)"
out="${v2_root}/tmp/eval-rn-${rn_version}"
template_dir="${v2_root}/tmp/template-${rn_version}"

# RC templates carry a hash suffix (0.89.0-rc.1-8daacc8); resolve the exact one.
# shellcheck disable=SC2016 # ${want} below is a JS template literal, not shell.
template_version="$(npm view @react-native-community/template versions --json \
  | node -e '
      const want = process.argv[1];
      const all = JSON.parse(require("fs").readFileSync(0, "utf8"));
      const hit = all.filter(v => v === want || v.startsWith(want + "-")).pop();
      if (!hit) { console.error(`no template for react-native ${want}`); process.exit(1); }
      console.log(hit);
    ' "${rn_version}")"
echo "Using @react-native-community/template@${template_version}" >&2

rm -rf "${template_dir}" "${out}"
mkdir -p "${template_dir}" "${out}"
(cd "${template_dir}" && npm pack --silent "@react-native-community/template@${template_version}" > /dev/null)
tar -xzf "${template_dir}"/*.tgz -C "${template_dir}"
template="${template_dir}/package/template"

# `.git` too: the workspace is the repository root, and the copy needs none
# of its history.
rsync -a \
  --exclude .git --exclude node_modules --exclude tmp --exclude .spm-trial \
  --exclude 'build/' --exclude Pods --exclude .gradle --exclude .cxx \
  --exclude TurboImageExample.xcworkspace --exclude Podfile.lock --exclude bun.lock \
  "${v2_root}/" "${out}/"
# The vendored Nuke xcframeworks are gitignored build output; reuse them if built.
if [[ -d "${v2_root}/packages/react-native-turbo-image/ios/vendor" ]]; then
  cp -R "${v2_root}/packages/react-native-turbo-image/ios/vendor" \
    "${out}/packages/react-native-turbo-image/ios/"
fi

node - "${template}" "${out}" <<'NODE'
const fs = require('fs');
const path = require('path');
const [template, out] = process.argv.slice(2);
const read = p => fs.readFileSync(p, 'utf8');
const isRnPackage = name =>
  name === 'react' || name === 'react-native' ||
  name.startsWith('@react-native/') || name.startsWith('@react-native-community/cli');

// package.json: align every RN-family version, adding new ones (e.g. RN 0.89
// moved `bundle` into @react-native/community-cli-plugin) to the example.
const tpl = JSON.parse(read(path.join(template, 'package.json')));
const tplVersions = { ...tpl.devDependencies, ...tpl.dependencies };
const appPkgPath = path.join(out, 'apps/example/package.json');
const app = JSON.parse(read(appPkgPath));
for (const field of ['dependencies', 'devDependencies']) {
  for (const [name, version] of Object.entries(tpl[field] ?? {})) {
    if (isRnPackage(name)) app[field][name] = version;
  }
}
fs.writeFileSync(appPkgPath, JSON.stringify(app, null, 2) + '\n');

// Every other workspace moves too, though only the example is built: one
// left on the old version (the bench app) pulls that React Native into the
// library's own node_modules, through its `react-native` peer. Metro then
// resolves the library's imports there, and the new Codegen's view config
// calls a function the old copy lacks, so the app dies at startup.
const workspaceDirs = ['packages', 'apps'].flatMap(dir =>
  fs.readdirSync(path.join(out, dir)).map(name => path.join(out, dir, name)));
for (const dir of workspaceDirs) {
  const pkgPath = path.join(dir, 'package.json');
  if (pkgPath === appPkgPath || !fs.existsSync(pkgPath)) continue;
  const pkg = JSON.parse(read(pkgPath));
  for (const field of ['dependencies', 'devDependencies']) {
    for (const name of Object.keys(pkg[field] ?? {})) {
      if (isRnPackage(name) && tplVersions[name]) pkg[field][name] = tplVersions[name];
    }
  }
  fs.writeFileSync(pkgPath, JSON.stringify(pkg, null, 2) + '\n');
}

// android/build.gradle: NDK as the template says; Kotlin never below 2.3.
const tplGradle = read(path.join(template, 'android/build.gradle'));
const pick = key => (tplGradle.match(new RegExp(`${key} = "([^"]+)"`)) ?? [])[1];
const ndk = pick('ndkVersion');
let kotlin = pick('kotlinVersion');
const [major, minor] = kotlin.split('.').map(Number);
if (major * 1000 + minor < 2003) {
  console.error(`template Kotlin ${kotlin} < 2.3; keeping the workspace's Kotlin`);
  kotlin = null;
}
const gradlePath = path.join(out, 'apps/example/android/build.gradle');
let gradle = read(gradlePath).replace(/ndkVersion = "[^"]+"/, `ndkVersion = "${ndk}"`);
if (kotlin) gradle = gradle.replace(/kotlinVersion = "[^"]+"/, `kotlinVersion = "${kotlin}"`);
fs.writeFileSync(gradlePath, gradle);

// MainActivity: templates change delegate wiring between versions. Found by
// name rather than at `com/helloworld/`, and renamed from the package it
// declares and the app name in app.json, so a template that moves or
// renames its app fails here instead of copying the wrong file.
const javaRoot = path.join(template, 'android/app/src/main/java');
const activities = fs
  .readdirSync(javaRoot, { recursive: true })
  .filter(file => path.basename(file) === 'MainActivity.kt');
if (activities.length !== 1) {
  console.error(`expected one MainActivity.kt under ${javaRoot}, found ${activities.length}`);
  process.exit(1);
}
const tplActivity = read(path.join(javaRoot, activities[0]));
const tplPackage = /^package (\S+)$/m.exec(tplActivity)?.[1];
const tplName = JSON.parse(read(path.join(template, 'app.json'))).name;
if (!tplPackage || !tplActivity.includes(`"${tplName}"`)) {
  console.error(`MainActivity.kt has no package line or does not name "${tplName}"`);
  process.exit(1);
}
const src = tplActivity
  .replace(`package ${tplPackage}`, 'package com.turboimageexample')
  .replace(`"${tplName}"`, '"TurboImageExample"');
fs.writeFileSync(
  path.join(out, 'apps/example/android/app/src/main/java/com/turboimageexample/MainActivity.kt'),
  src,
);
console.error(`react-native ${tpl.dependencies['react-native']}, ndk ${ndk}, kotlin ${kotlin ?? '(kept)'}`);
NODE

(cd "${out}" && bun install > /dev/null)

# Fail here, not at app startup, if a second React Native is still installed
# where the workspaces resolve it.
want="$(node -p 'require(process.argv[1]).dependencies["react-native"]' "${template}/package.json")"
for manifest in "${out}"/node_modules/react-native/package.json \
  "${out}"/{apps,packages}/*/node_modules/react-native/package.json; do
  [[ -f "${manifest}" ]] || continue
  got="$(node -p 'require(process.argv[1]).version' "${manifest}")"
  if [[ "${got}" != "${want}" ]]; then
    echo "FAIL: ${manifest#"${out}"/} is react-native ${got}, not ${want}" >&2
    exit 1
  fi
done
echo "${out}"
