# Contributing

Contributions are always welcome, no matter how large or small!

We want this community to be friendly and respectful to each other. Please follow it in all your interactions with the project. Before contributing, please read the [code of conduct](./CODE_OF_CONDUCT.md).

## Which version

- **2.0** is on `main`. Its toolchain is Bun, oxlint and oxfmt, a C++ core tested with GoogleTest, and the CI workflow `.github/workflows/v2-ci.yml`. Setup, commands and releases are in the [README](./README.md); the rules every change follows are in [`docs/architecture.md`](./docs/architecture.md).
- **1.x** fixes go to the [`1.x`](https://github.com/duguyihou/react-native-turbo-image/tree/1.x) branch, whose own CONTRIBUTING.md covers its Yarn setup and release.

## Before you commit

There are no git hooks on `main` yet, so run the checks yourself:

```sh
bun run lint
bun run format:check
bun run format:native:check   # C, C++, Objective-C(++), Swift, Kotlin; needs clang-format 23.1.4, Xcode and Java
bun run typecheck
bun run test
```

Native changes also need the matching native tests (`bun run test:core`, `test:ios`, `test:ios:view`, `test:android`); see the README.

### Commit message convention

We follow the [conventional commits specification](https://www.conventionalcommits.org/en) for our commit messages:

- `fix`: bug fixes, e.g. fix crash due to deprecated method.
- `feat`: new features, e.g. add new method to the module.
- `refactor`: code refactor, e.g. migrate from class components to hooks.
- `docs`: changes into documentation, e.g. add usage example for the module.
- `test`: adding or updating tests, e.g. add integration tests using detox.
- `chore`: tooling changes, e.g. change CI config.

### Sending a pull request

> **Working on your first pull request?** You can learn how from this _free_ series: [How to Contribute to an Open Source Project on GitHub](https://app.egghead.io/playlists/how-to-contribute-to-an-open-source-project-on-github).

When you're sending a pull request:

- Prefer small pull requests focused on one change.
- Verify that linters and tests are passing.
- Review the documentation to make sure it looks good.
- Follow the pull request template when opening a pull request.
- For pull requests that change the API or implementation, discuss with maintainers first by opening an issue.
