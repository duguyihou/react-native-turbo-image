# Releasing

The workflow `.github/workflows/v2-publish.yml` publishes a pre-release, such
as `2.0.0-beta.2`, under npm's `next` dist-tag. It publishes a stable version,
such as `2.0.0`, under `latest`. `npm install react-native-turbo-image`
installs the `latest` version.

## Publish a version

1. Set the version in `packages/react-native-turbo-image/package.json`.
2. Add a `## <version>` section to `CHANGELOG.md`, such as `## 2.0.0-beta.2`.
   List what an app can notice: breaking changes, additions, fixes. The
   workflow refuses to publish a version without one.
3. Push that commit to a pull request, and wait for `v2 CI` to pass on it.
4. Tag the commit and push the tag:

   ```sh
   git tag v2.0.0-beta.2 && git push origin v2.0.0-beta.2
   ```

The workflow then does these steps:

1. Checks that the tag matches `package.json`, that `CHANGELOG.md` has a
   section for the version, and that `v2 CI` passed on the commit.
2. Builds the Nuke frameworks.
3. Publishes with npm's trusted publishing, which adds a provenance
   attestation.
4. Creates a GitHub release for the tag. Its notes are the version's
   `CHANGELOG.md` section, followed by a list GitHub writes of the pull
   requests merged since the previous `v2.*` tag.

A pre-release gets a GitHub pre-release. A stable version gets a full
release, marked latest, whose list of pull requests starts at the previous
stable `v2.*` tag.

## Rehearse a release

Run the workflow by hand from the **Actions** tab. A manual run is a dry run
unless you set its `dry-run` input to `false`.

## One-time setup

On npmjs.com, open **react-native-turbo-image** > **Settings** > **Trusted
publisher** > **GitHub Actions**. Set the repository to
`duguyihou/react-native-turbo-image` and the workflow to `v2-publish.yml`.
Also select **Allow npm publish**. Without it, the publish fails with
`E403 OIDC permission denied`.
