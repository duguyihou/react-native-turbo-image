#!/usr/bin/env bash
# Prints the body of a version's `## <version>` section in CHANGELOG.md:
# the lines after its heading, up to the next `## ` heading.
#
#   scripts/changelog-section.sh 2.0.0-beta.4
#
# Fails when the section is missing or empty. v2-publish.yml runs this before
# `npm publish`, so a version without a changelog entry is never published,
# and passes the output to the GitHub release as its notes.
set -euo pipefail

version="${1:?usage: changelog-section.sh <version>}"
changelog="$(dirname "$0")/../CHANGELOG.md"

# The heading is matched whole, so 2.0.0 never matches 2.0.0-beta.4.
body="$(awk -v heading="## ${version}" '
  $0 == heading { found = 1; next }
  found && /^## / { exit }
  found { print }
' "${changelog}")"

if [[ -z "${body//[[:space:]]/}" ]]; then
  echo "CHANGELOG.md has no '## ${version}' section, or it is empty." >&2
  exit 1
fi

# Leading and trailing blank lines are left in: GitHub's Markdown ignores them.
printf '%s\n' "${body}"
