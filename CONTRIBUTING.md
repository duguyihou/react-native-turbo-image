# Contributing

Read the [code of conduct](CODE_OF_CONDUCT.md) before you contribute.

## Choose a branch

- **2.0** is on `main`. It uses Bun to install and run scripts, and oxlint
  and oxfmt to lint and format. GoogleTest tests the C++ core, and
  `.github/workflows/v2-ci.yml` runs CI. The rules that every change follows
  are in [`docs/architecture.md`](docs/architecture.md).
- **1.x** fixes go to the
  [`1.x`](https://github.com/duguyihou/react-native-turbo-image/tree/1.x)
  branch. Its own `CONTRIBUTING.md` covers its Yarn setup and release.

## Set up the repository

```sh
bun install                         # hoisted node_modules (see bunfig.toml)
bun run check:versions              # manifests agree with scripts/native-versions.env
```

## Run the tests

```sh
bun run test                        # JS unit tests (Jest)
bun run test:core                   # C++ core (GoogleTest)
bun run test:ios                    # Nuke adapter tests on an iPhone simulator
bun run test:ios:view               # iOS view tests, hosted by the example app (after its pod install)
bun run test:android                # Coil adapter and Android view tests on a connected device or emulator
```

## Run the example app

```sh
# iOS (CocoaPods)
bun run vendor:nuke                 # builds TINuke.xcframework and TINukeUI.xcframework from the pinned Nuke tag
(cd apps/example/ios && pod install)
bun run example:ios

# Android
bun run example:android                              # debug
(cd apps/example && bun run build:android:release)   # R8 release build
```

To run the app, start Metro with `cd apps/example && npx react-native start`.
Then launch the app from Xcode or Android Studio, or with
`npx react-native run-ios` or `npx react-native run-android`.

If you change the Codegen spec (`src/TurboImageViewNativeComponent.ts`), run
`pod install` again. iOS Codegen runs during `pod install`, not during the
Xcode build.

## Before you commit

The repository has no git hooks, so run these checks yourself:

```sh
bun run lint
bun run format:check
bun run format:native:check   # C, C++, Objective-C(++), Swift, Kotlin; needs clang-format 23.1.4, Xcode and Java
bun run typecheck
bun run test
```

If you change native code, also run the matching native tests from
[Run the tests](#run-the-tests).

## Write commit messages

Commit messages follow
[Conventional Commits](https://www.conventionalcommits.org/en). Use one of
these types:

- `fix`: a bug fix
- `feat`: a new feature
- `refactor`: a change to code structure that keeps behavior the same
- `docs`: a documentation change
- `test`: a new or changed test
- `chore`: a tooling or CI change

## Open a pull request

- Keep each pull request to one change.
- Make sure the linters and tests pass.
- Update the documentation that the change affects.
- Before you change the API or the implementation, open an issue to discuss
  it with the maintainers.

## Release

Maintainers publish releases. The steps are in
[`docs/releasing.md`](docs/releasing.md).
