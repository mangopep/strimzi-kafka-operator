#!/usr/bin/env bash
# TEMPORARY stage-3 smoke check (never part of the upstream PR).
# Proves what is being tested: HEAD must descend linearly from the recorded upstream-main base, differ from it in exactly the expected files, and
# the nine PR implementation files must be byte-identical (same git blob) to the reviewed PR commit.
# usage: verify_integrity.sh <base-sha> <expected-files-list> <expected-blobs-list> [expected-blob-count=9]   (run inside the git checkout)
set -euo pipefail
BASE_SHA="${1:?base sha}"; EXPECTED_FILES="${2:?expected files}"; EXPECTED_BLOBS="${3:?expected blobs}"; EXPECTED_BLOB_COUNT="${4:-9}"
fail() { echo "INTEGRITY FAILURE: $*" >&2; exit 1; }

git cat-file -e "$BASE_SHA^{commit}" 2>/dev/null || fail "base commit $BASE_SHA is not available (checkout too shallow, or wrong base)"
git merge-base --is-ancestor "$BASE_SHA" HEAD || fail "HEAD does not descend from the upstream-main base $BASE_SHA"
merges="$(git rev-list --merges "$BASE_SHA..HEAD" | wc -l | tr -d ' ')"
[ "$merges" = "0" ] || fail "the history above the base contains $merges merge commit(s)"
commits="$(git rev-list --count "$BASE_SHA..HEAD")"
[ "$commits" -ge 1 ] || fail "there is no commit above the base"
echo "base revision OK: $BASE_SHA ($commits linear commit(s) above it)"

changed="$(git diff --name-only "$BASE_SHA" HEAD | LC_ALL=C sort)"
expected="$(LC_ALL=C sort "$EXPECTED_FILES")"
if [ "$changed" != "$expected" ]; then
  echo "--- files changed since the base but not expected, or expected but not changed:" >&2
  diff <(echo "$expected") <(echo "$changed") >&2 || true
  fail "the set of changed files differs from the approved list"
fi
echo "changed-file set OK: $(echo "$changed" | wc -l | tr -d ' ') files"

count=0
while read -r blob path; do
  [ -n "$blob" ] || continue
  actual="$(git rev-parse "HEAD:$path")" || fail "missing $path"
  [ "$actual" = "$blob" ] || fail "$path has blob $actual, expected $blob (not the reviewed PR content)"
  count=$((count + 1))
done < "$EXPECTED_BLOBS"
[ "$count" = "$EXPECTED_BLOB_COUNT" ] || fail "expected $EXPECTED_BLOB_COUNT blob hashes, checked $count"
echo "blob integrity OK: $count PR implementation files are byte-identical to the reviewed commit"
