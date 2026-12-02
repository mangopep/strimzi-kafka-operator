#!/usr/bin/env bash
# TEMPORARY stage-3 smoke runner (never part of the upstream PR).
# usage: run_variant.sh <candidate|baseline> <output-dir>
#   candidate: the tree as checked out (upstream main + the nine PR files)
#   baseline : the SAME checkout with the nine PR files reverted to upstream main's version and the builder-based smoke class removed
# The success marker VARIANT_SUCCESS is created only if Maven succeeded AND the Failsafe checker confirmed all five tests ran cleanly.
set -euo pipefail
VARIANT="${1:?candidate|baseline}"; OUT_REL="${2:?output directory}"
PY="${PYTHON:-python3}"
HERE="$(cd "$(dirname "$0")" && pwd)"
SMOKE_PKG=systemtest/src/test/java/io/strimzi/systemtest/performance/smoke
case "$VARIANT" in
  candidate) IT_CLASS=PerformanceReportSmokeBuilderST ;;
  baseline)  IT_CLASS=PerformanceReportSmokeLegacyST ;;
  *) echo "unknown variant '$VARIANT'" >&2; exit 2 ;;
esac
FQCN="io.strimzi.systemtest.performance.smoke.$IT_CLASS"
TESTS="testUserOperatorCapacityReport,testUserOperatorScalabilityReport,testUserOperatorLatencyReport,testTopicOperatorCapacityReport,testTopicOperatorScalabilityReport"
mkdir -p "$OUT_REL"; OUT="$(cd "$OUT_REL" && pwd)"; rm -f "$OUT/VARIANT_SUCCESS"

# The baseline preparation REWRITES the checkout (git checkout / git rm / removing build output). It must therefore only ever run in the ephemeral checkout of a
# GitHub-hosted runner for the allowlisted fork and branch pattern. The only other accepted place is a disposable clone that was explicitly marked by
# creating the file .git/STAGE3_DISPOSABLE_CLONE inside it (used by the local rehearsal).
require_ephemeral_ci_worktree() {
  local why="" toplevel workspace
  [ "${GITHUB_ACTIONS:-}" = "true" ] || why="not running in GitHub Actions"
  [ "${RUNNER_ENVIRONMENT:-}" = "github-hosted" ] || why="${why:+$why; }the runner is not GitHub-hosted"
  [ "${GITHUB_REPOSITORY:-}" = "mangopep/strimzi-kafka-operator" ] || why="${why:+$why; }the repository is not mangopep/strimzi-kafka-operator"
  case "${GITHUB_REF_NAME:-}" in stage3-smoke/*) ;; *) why="${why:+$why; }the branch is not stage3-smoke/*" ;; esac
  toplevel="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  workspace="$(cd "${GITHUB_WORKSPACE:-/nonexistent}" 2>/dev/null && pwd -P || true)"
  { [ -n "$toplevel" ] && [ "$(cd "$toplevel" && pwd -P)" = "$workspace" ]; } || why="${why:+$why; }the git checkout is not the Actions workspace"
  [ -n "${BASE_SHA:-}" ] && [ "$(git rev-parse HEAD~1 2>/dev/null || true)" = "$BASE_SHA" ] || why="${why:+$why; }HEAD~1 is not the recorded upstream-main base"
  if [ -z "$why" ]; then return 0; fi
  if [ -f "$(git rev-parse --git-dir 2>/dev/null || echo /nonexistent)/STAGE3_DISPOSABLE_CLONE" ]; then echo "(disposable clone marker found: rewriting allowed)"; return 0; fi
  echo "REFUSED: the baseline preparation rewrites the checkout and is only allowed in the ephemeral CI worktree: $why" >&2
  exit 3
}

if [ "$VARIANT" = baseline ]; then
  require_ephemeral_ci_worktree
  echo "--- preparing the baseline tree: reverting the nine PR files to upstream main (HEAD~1)"
  while read -r _blob path; do
    [ -n "$path" ] || continue
    if git cat-file -e "HEAD~1:$path" 2>/dev/null; then git checkout HEAD~1 -- "$path"; else git rm -q -f -- "$path"; fi
  done < "$HERE/expected-blobs.txt"
  git rm -q -f -- "$SMOKE_PKG/PerformanceReportSmokeBuilderST.java"
  # build outputs of THIS job's own checkout only, removed so that no stale builder class can remain
  rm -rf systemtest/target/classes systemtest/target/test-classes
fi

export PERFORMANCE_DIR="$OUT/performance/"
export TEST_LOG_DIR="$OUT/systemtest-logs"
export RESOURCE_ALLOCATION_STRATEGY="${RESOURCE_ALLOCATION_STRATEGY:-NOT_SHARED}"

TIMEOUT_PREFIX=""
if command -v timeout >/dev/null 2>&1; then TIMEOUT_PREFIX="timeout ${MVN_TIMEOUT_SECONDS:-1800}"; fi
echo "--- running $IT_CLASS ($VARIANT) with Maven/Failsafe, no automatic retry"
set +e
$TIMEOUT_PREFIX mvn -B -V -f systemtest/pom.xml verify -Pall \
  -Dit.test="$IT_CLASS" -Dskip.surefire.tests -Dmaven.javadoc.skip=true \
  -Djunit.jupiter.execution.parallel.enabled=false -Dfailsafe.rerunFailingTestsCount=0 \
  -s ./.azure/systemtests/systemtest-settings.xml 2>&1 | tee "$OUT/maven.log"
rc="${PIPESTATUS[0]}"
set -e
mkdir -p "$OUT/failsafe-reports"
cp -R systemtest/target/failsafe-reports/. "$OUT/failsafe-reports/" 2>/dev/null || echo "(no failsafe reports were produced)"
if [ "$rc" -ne 0 ]; then echo "VARIANT FAILURE: Maven exited with $rc" >&2; exit "$rc"; fi

"$PY" -I "$HERE/check_failsafe.py" --reports-dir systemtest/target/failsafe-reports --class "$FQCN" --tests "$TESTS"
[ -d "$PERFORMANCE_DIR" ] || { echo "VARIANT FAILURE: Maven succeeded but wrote no performance reports to $PERFORMANCE_DIR" >&2; exit 1; }
touch "$OUT/VARIANT_SUCCESS"
echo "VARIANT OK: $VARIANT"
