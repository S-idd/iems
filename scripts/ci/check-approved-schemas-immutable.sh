#!/bin/sh
# Fails if a PR modifies, deletes or renames an approved schema version.
#   check-approved-schemas-immutable.sh <base-ref>      e.g. origin/main
#
# Approved = a version file <dir>/<contract-id>/v<N>.json under contracts/, api-contracts/ or
# runtime-contracts/ that already exists on the base branch. Such a file never changes: a change to
# a contract is a NEW file v<N+1>.json (which the owner approves through CODEOWNERS).
# candidate.json and metadata.yaml are not approved versions and may change.
# Used by the "Approved schemas are immutable" job in .github/workflows/ci.yml.
set -eu

if [ "$#" -ne 1 ]; then
  echo "usage: $0 <base-ref>" >&2
  exit 2
fi
base=$1

# Three dots: compare with the merge base, so commits that landed on the base branch after the PR
# was opened do not count as changes made by the PR. --no-renames: a rename shows as D + A.
changes=$(git diff --name-status --no-renames "$base"...HEAD -- contracts api-contracts runtime-contracts)

echo "Contract files changed by this PR (against $base):"
if [ -z "$changes" ]; then
  echo "  (none)"
  exit 0
fi
printf '%s\n' "$changes" | sed 's/^/  /'

pattern='^(contracts|api-contracts|runtime-contracts)/[^/]+/v[0-9]+\.json$'
bad=$(printf '%s\n' "$changes" | awk -v p="$pattern" '$1 != "A" && $2 ~ p { print $1 "\t" $2 }')

if [ -n "$bad" ]; then
  echo
  echo "FAIL: approved schema versions are immutable. These existing versions were changed:"
  printf '%s\n' "$bad" | sed 's/^/  /'
  echo "Add a new version file (v<N+1>.json) instead; the owner approves it through CODEOWNERS."
  exit 1
fi

added=$(printf '%s\n' "$changes" | awk -v p="$pattern" '$1 == "A" && $2 ~ p { print $2 }')
echo
if [ -n "$added" ]; then
  echo "New approved versions proposed (need the owner's review):"
  printf '%s\n' "$added" | sed 's/^/  /'
fi
echo "OK: no existing approved schema version was modified or deleted."
