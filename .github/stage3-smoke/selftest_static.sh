#!/usr/bin/env bash
# TEMPORARY stage-3 smoke negative controls that need no Kubernetes (never part of the upstream PR).
# Every control that must FAIL is run through expect_fail; the unmodified behaviour must PASS through expect_pass.
# The script exits 0 only if EVERY control behaved as expected AND the expected number of controls was executed.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PY="${PYTHON:-python3}"
EXPECTED_CONTROLS=43
ran=0; bad=0
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

expect_pass() { desc="$1"; shift; ran=$((ran + 1)); if "$@" >"$TMP/out.log" 2>&1; then echo "OK   (passes as it must)  $desc"; else echo "BAD  $desc  <-- unexpectedly FAILED"; sed 's/^/       /' "$TMP/out.log" | tail -8; bad=$((bad + 1)); fi; }
expect_fail() { desc="$1"; shift; ran=$((ran + 1)); if "$@" >"$TMP/out.log" 2>&1; then echo "BAD  $desc  <-- unexpectedly PASSED (the harness would not detect this)"; bad=$((bad + 1)); else echo "OK   (fails as it must)   $desc"; fi; }

# ---- 1. Failsafe checker: skipped / failed / errored / zero / missing tests (7 controls inside the python self-test) ----
ran=$((ran + 7)); "$PY" -I "$HERE/check_failsafe.py" --self-test >"$TMP/out.log" 2>&1 && echo "OK   Failsafe checker detects skipped, failed, errored, zero and missing tests (7 sub-controls)" || { echo "BAD  Failsafe checker self-test"; cat "$TMP/out.log"; bad=$((bad + 7)); }

# ---- 2. image drift gate (3 sub-controls) ----
ran=$((ran + 3)); "$PY" -I "$HERE/check_image_drift.py" --self-test >"$TMP/out.log" 2>&1 && echo "OK   image drift gate detects drift and lookup failure (3 sub-controls)" || { echo "BAD  image drift self-test"; cat "$TMP/out.log"; bad=$((bad + 3)); }

# ---- 3. source integrity gate on a throwaway git repository ----
R="$TMP/repo"; mkdir -p "$R"; (
  cd "$R" && git init -q . && git config user.email t@example.invalid && git config user.name selftest && git config commit.gpgsign false
  echo base > base.txt && echo orig > pr.txt && git add -A && git commit -q -m base
  git rev-parse HEAD > ../base.sha
  echo changed > pr.txt && echo stage > stage.txt && git add -A && git commit -q -m candidate
  printf 'pr.txt\nstage.txt\n' > ../files.txt
  printf '%s  pr.txt\n' "$(git rev-parse HEAD:pr.txt)" > ../blobs.txt
)
BASE="$(cat "$TMP/base.sha")"
expect_pass "integrity: correct base, files and blobs" bash -c "cd '$R' && '$HERE/verify_integrity.sh' '$BASE' '$TMP/files.txt' '$TMP/blobs.txt' 1"
expect_fail "integrity: wrong base revision" bash -c "cd '$R' && '$HERE/verify_integrity.sh' 0000000000000000000000000000000000000000 '$TMP/files.txt' '$TMP/blobs.txt' 1"
printf 'pr.txt\n' > "$TMP/files-missing.txt"
expect_fail "integrity: an unexpected extra file is changed" bash -c "cd '$R' && '$HERE/verify_integrity.sh' '$BASE' '$TMP/files-missing.txt' '$TMP/blobs.txt' 1"
printf '%s  pr.txt\n' "0123456789012345678901234567890123456789" > "$TMP/blobs-wrong.txt"
expect_fail "integrity: implementation file differs from the reviewed blob" bash -c "cd '$R' && '$HERE/verify_integrity.sh' '$BASE' '$TMP/files.txt' '$TMP/blobs-wrong.txt' 1"

# ---- 4. resource gates (fake /proc/meminfo, measured CPU and disk) ----
printf 'MemTotal:       16000000 kB\nMemAvailable:   14000000 kB\n' > "$TMP/meminfo"
expect_pass "preflight: ample resources" env PREFLIGHT_MEMINFO="$TMP/meminfo" MIN_CPUS=1 MIN_MEM_AVAILABLE_MIB=1024 MIN_DISK_FREE_GIB=1 "$HERE/preflight.sh"
expect_fail "preflight: not enough CPUs" env PREFLIGHT_MEMINFO="$TMP/meminfo" MIN_CPUS=9999 MIN_MEM_AVAILABLE_MIB=1024 MIN_DISK_FREE_GIB=1 "$HERE/preflight.sh"
expect_fail "preflight: not enough memory" env PREFLIGHT_MEMINFO="$TMP/meminfo" MIN_CPUS=1 MIN_MEM_AVAILABLE_MIB=999999999 MIN_DISK_FREE_GIB=1 "$HERE/preflight.sh"
expect_fail "preflight: not enough disk" env PREFLIGHT_MEMINFO="$TMP/meminfo" MIN_CPUS=1 MIN_MEM_AVAILABLE_MIB=1024 MIN_DISK_FREE_GIB=999999 "$HERE/preflight.sh"

# ---- 5. Kubernetes readiness gate with stub kubectl ----
mkdir -p "$TMP/kube-ok" "$TMP/kube-nowait" "$TMP/kube-noworker"
make_kubectl() {  # $1 dir, $2 behaviour
  cat > "$1/kubectl" <<EOS
#!/usr/bin/env bash
case "\$*" in
  version*) echo "stub version" ;;
  wait*) [ "$2" = "nowait" ] && { echo "timed out waiting for the condition" >&2; exit 1; }; echo "nodes ready" ;;
  "get --raw"*) echo -n ok ;;
  "get nodes --no-headers"*) echo "cp Ready control-plane 1m v1"; [ "$2" != "noworker" ] && echo "w1 Ready <none> 1m v1"; true ;;
  "get nodes"*) echo "NAME STATUS" ;;
  *) echo "stub: \$*" ;;
esac
EOS
  chmod +x "$1/kubectl"
}
make_kubectl "$TMP/kube-ok" ok; make_kubectl "$TMP/kube-nowait" nowait; make_kubectl "$TMP/kube-noworker" noworker
expect_pass "readiness: nodes Ready and a worker exists" env PATH="$TMP/kube-ok:$PATH" "$HERE/wait_ready.sh"
expect_fail "readiness: nodes never become Ready (timeout)" env PATH="$TMP/kube-nowait:$PATH" "$HERE/wait_ready.sh"
expect_fail "readiness: no worker node" env PATH="$TMP/kube-noworker:$PATH" "$HERE/wait_ready.sh"

# ---- 6. variant runner: Maven failure and "Maven succeeded but nothing ran" must never produce the success marker ----
W="$TMP/work"; mkdir -p "$W/systemtest" "$W/.azure/systemtests"; : > "$W/.azure/systemtests/systemtest-settings.xml"
mkdir -p "$TMP/mvn-fail" "$TMP/mvn-empty" "$TMP/mvn-good"
printf '#!/usr/bin/env bash\necho "stub mvn failing"; exit 1\n' > "$TMP/mvn-fail/mvn"
printf '#!/usr/bin/env bash\necho "stub mvn: BUILD SUCCESS (but no tests, no reports)"; exit 0\n' > "$TMP/mvn-empty/mvn"
cat > "$TMP/mvn-good/mvn" <<EOS
#!/usr/bin/env bash
mkdir -p systemtest/target/failsafe-reports "\$PERFORMANCE_DIR/ts"
$PY -I - <<'PYEOF'
import sys
sys.path.insert(0, "$HERE")
import check_failsafe as c
c.write_fixture("systemtest/target/failsafe-reports", "io.strimzi.systemtest.performance.smoke.PerformanceReportSmokeBuilderST",
    ["testUserOperatorCapacityReport","testUserOperatorScalabilityReport","testUserOperatorLatencyReport","testTopicOperatorCapacityReport","testTopicOperatorScalabilityReport"])
PYEOF
echo "stub mvn: BUILD SUCCESS"
EOS
chmod +x "$TMP/mvn-fail/mvn" "$TMP/mvn-empty/mvn" "$TMP/mvn-good/mvn"
marker_absent() { [ ! -e "$1/VARIANT_SUCCESS" ]; }
expect_fail "runner: Maven exits non-zero" bash -c "cd '$W' && PATH='$TMP/mvn-fail:$PATH' '$HERE/run_variant.sh' candidate '$TMP/o1'"
expect_pass "runner: no success marker after a Maven failure" marker_absent "$TMP/o1"
expect_fail "runner: Maven 'succeeds' but no tests ran / no reports" bash -c "cd '$W' && PATH='$TMP/mvn-empty:$PATH' '$HERE/run_variant.sh' candidate '$TMP/o2'"
expect_pass "runner: no success marker when nothing ran" marker_absent "$TMP/o2"
expect_pass "runner: clean five-test run produces the success marker" bash -c "cd '$W' && PATH='$TMP/mvn-good:$PATH' '$HERE/run_variant.sh' candidate '$TMP/o3' && [ -e '$TMP/o3/VARIANT_SUCCESS' ]"

# ---- 7. guard of the checkout-rewriting baseline preparation (throwaway repo shaped like the real branch) ----
GR="$TMP/guardrepo"; mkdir -p "$GR"; (
  cd "$GR" && git init -q . && git config user.email t@example.invalid && git config user.name selftest && git config commit.gpgsign false
  while read -r _b path; do case "$path" in *DataBuilder.java) ;; *) mkdir -p "$(dirname "$path")"; echo "upstream main version" > "$path" ;; esac; done < "$HERE/expected-blobs.txt"
  git add -A && git commit -q -m base && git rev-parse HEAD > ../guard-base.sha
  while read -r _b path; do mkdir -p "$(dirname "$path")"; echo "PR version" > "$path"; done < "$HERE/expected-blobs.txt"
  mkdir -p systemtest/src/test/java/io/strimzi/systemtest/performance/smoke
  echo builder-smoke > systemtest/src/test/java/io/strimzi/systemtest/performance/smoke/PerformanceReportSmokeBuilderST.java
  echo legacy-smoke > systemtest/src/test/java/io/strimzi/systemtest/performance/smoke/PerformanceReportSmokeLegacyST.java
  git add -A && git commit -q -m candidate
)
GBASE="$(cat "$TMP/guard-base.sha")"
# resets the throwaway guard repository, and ONLY if it is a directory strictly inside this self-test's own temp directory
reset_guard_repo() { [ -n "$TMP" ] && [ -n "$GR" ] && case "$GR" in "$TMP"/*) [ -d "$GR/.git" ] && git -C "$GR" reset -q --hard HEAD >/dev/null 2>&1 && git -C "$GR" clean -fdq >/dev/null 2>&1 ;; *) return 1 ;; esac; }
mkdir -p "$TMP/mvn-auto"; cat > "$TMP/mvn-auto/mvn" <<EOS
#!/usr/bin/env bash
fq=Legacy; [ -f systemtest/src/test/java/io/strimzi/systemtest/performance/smoke/PerformanceReportSmokeBuilderST.java ] && fq=Builder
mkdir -p systemtest/target/failsafe-reports "\$PERFORMANCE_DIR/ts"
$PY -I - "\$fq" <<'PYEOF2'
import sys
sys.path.insert(0, "$HERE")
import check_failsafe as c
c.write_fixture("systemtest/target/failsafe-reports", "io.strimzi.systemtest.performance.smoke.PerformanceReportSmoke" + sys.argv[1] + "ST",
    ["testUserOperatorCapacityReport","testUserOperatorScalabilityReport","testUserOperatorLatencyReport","testTopicOperatorCapacityReport","testTopicOperatorScalabilityReport"])
PYEOF2
EOS
chmod +x "$TMP/mvn-auto/mvn"
state() { git -C "$GR" status --porcelain | sort | shasum | cut -c1-12; git -C "$GR" ls-files -s | shasum | cut -c1-12; }
ci_env() { env -i PATH="$TMP/mvn-auto:$PATH" HOME="$HOME" PYTHON="$PY" GITHUB_ACTIONS=true RUNNER_ENVIRONMENT=github-hosted GITHUB_REPOSITORY=mangopep/strimzi-kafka-operator GITHUB_REF_NAME=stage3-smoke/x GITHUB_WORKSPACE="$GR" BASE_SHA="$GBASE" "$@"; }
run_baseline() { ( cd "$GR" && "$@" bash "$HERE/run_variant.sh" baseline "$TMP/gout-$RANDOM" ); }
BEFORE="$(state)"
expect_fail "guard: baseline outside GitHub Actions is refused" bash -c "cd '$GR' && env -i PATH='$TMP/mvn-auto:$PATH' HOME='$HOME' PYTHON='$PY' bash '$HERE/run_variant.sh' baseline '$TMP/g1'"
expect_pass "guard: the refusal left the checkout completely untouched" test "$BEFORE" = "$(state)"
expect_fail "guard: wrong repository (strimzi/strimzi-kafka-operator) is refused" run_baseline ci_env GITHUB_REPOSITORY=strimzi/strimzi-kafka-operator
expect_fail "guard: self-hosted runner is refused" run_baseline ci_env RUNNER_ENVIRONMENT=self-hosted
expect_fail "guard: branch outside stage3-smoke/* is refused" run_baseline ci_env GITHUB_REF_NAME=main
expect_fail "guard: workspace that is not this checkout is refused" run_baseline ci_env GITHUB_WORKSPACE="$TMP"
expect_fail "guard: HEAD~1 that is not the recorded base is refused" run_baseline ci_env BASE_SHA=0000000000000000000000000000000000000000
expect_pass "guard: still untouched after all refusals" test "$BEFORE" = "$(state)"
baseline_ok() { [ -e "$1/VARIANT_SUCCESS" ] \
  && [ "$(cat "$GR/systemtest/src/main/java/io/strimzi/systemtest/performance/report/UserOperatorPerformanceReporter.java")" = "upstream main version" ] \
  && [ ! -e "$GR/systemtest/src/main/java/io/strimzi/systemtest/performance/report/BasePerformanceDataBuilder.java" ] \
  && [ ! -e "$GR/systemtest/src/test/java/io/strimzi/systemtest/performance/smoke/PerformanceReportSmokeBuilderST.java" ]; }
ci_baseline_ok() { ( cd "$GR" && env -i PATH="$TMP/mvn-auto:$PATH" HOME="$HOME" PYTHON="$PY" GITHUB_ACTIONS=true RUNNER_ENVIRONMENT=github-hosted GITHUB_REPOSITORY=mangopep/strimzi-kafka-operator GITHUB_REF_NAME=stage3-smoke/x GITHUB_WORKSPACE="$GR" BASE_SHA="$GBASE" bash "$HERE/run_variant.sh" baseline "$TMP/g-ok" ) && baseline_ok "$TMP/g-ok"; }
expect_pass "guard: exact CI context is accepted, reverts the nine files to upstream, removes the builder classes and the builder smoke class" ci_baseline_ok
reset_guard_repo
touch "$GR/.git/STAGE3_DISPOSABLE_CLONE"
expect_pass "guard: a disposable clone explicitly marked by .git/STAGE3_DISPOSABLE_CLONE is accepted" bash -c "cd '$GR' && env -i PATH='$TMP/mvn-auto:$PATH' HOME='$HOME' PYTHON='$PY' bash '$HERE/run_variant.sh' baseline '$TMP/g-marker' && [ -e '$TMP/g-marker/VARIANT_SUCCESS' ]"
rm -f "$GR/.git/STAGE3_DISPOSABLE_CLONE"; reset_guard_repo
tracked() { git -C "$GR" diff --quiet HEAD && git -C "$GR" ls-files -s | shasum | cut -c1-12; }
BEFORE="$(tracked)"
expect_pass "guard: candidate mode never rewrites the checkout" bash -c "cd '$GR' && env -i PATH='$TMP/mvn-auto:$PATH' HOME='$HOME' PYTHON='$PY' bash '$HERE/run_variant.sh' candidate '$TMP/g-cand' && [ -e '$TMP/g-cand/VARIANT_SUCCESS' ]"
expect_pass "guard: no tracked file was modified by the candidate run (untracked build output is expected)" test -n "$BEFORE" -a "$BEFORE" = "$(tracked)"

# ---- 8. clean-state gate with stub kubectl ----
mkdir -p "$TMP/cs"; cat > "$TMP/cs/kubectl" <<'EOS'
#!/usr/bin/env bash
cnt="$STUB_DIR/count"; n=$(cat "$cnt" 2>/dev/null || echo 0)
case "$*" in
  "get kafka -A --no-headers") n=$((n+1)); echo $n > "$cnt"
     case "$STUB_MODE" in
       clean) echo "No resources found" >&2 ;;
       stuck) echo "ns1 my-cluster 3 True" ;;
       clears) [ $n -le 2 ] && echo "ns1 my-cluster 3 True" || echo "No resources found" >&2 ;;
       broken) echo "The connection to the server was refused" >&2; exit 1 ;;
       nocrd) echo "error: the server doesn't have a resource type \"kafka\"" >&2; exit 1 ;;
     esac ;;
  "get "*"-A --no-headers") if [ "$STUB_MODE" = nocrd ]; then echo "error: the server doesn't have a resource type" >&2; exit 1; fi; echo "No resources found" >&2 ;;
  "get pods -A -l"*) echo "No resources found" >&2 ;;
  *) echo "stub: $*" ;;
esac
EOS
chmod +x "$TMP/cs/kubectl"
cs() { mode="$1"; shift; STUB_DIR="$TMP/cs-$mode"; rm -rf "$STUB_DIR"; mkdir -p "$STUB_DIR"; env STUB_DIR="$STUB_DIR" STUB_MODE="$mode" PATH="$TMP/cs:$PATH" CLEAN_TIMEOUT_SECONDS=6 CLEAN_POLL_SECONDS=1 bash "$HERE/assert_clean_cluster.sh" "$mode" "$TMP/cs-$mode.state"; }
expect_pass "clean state: nothing left is accepted" cs clean
expect_pass "clean state: leftovers that disappear within the bound are accepted" cs clears
expect_pass "clean state: CRD not installed yet (no instances possible) is accepted" cs nocrd
expect_fail "clean state: leftovers that never disappear are refused after the bound" cs stuck
expect_fail "clean state: an unreadable cluster is refused, never assumed clean" cs broken

echo "-----"
echo "controls executed: $ran (expected $EXPECTED_CONTROLS), unexpected results: $bad"
if [ "$ran" -ne "$EXPECTED_CONTROLS" ]; then echo "SELF-TEST FAILURE: wrong number of controls executed"; exit 1; fi
[ "$bad" -eq 0 ] && { echo "STATIC SELF-TEST PASSED"; exit 0; } || { echo "STATIC SELF-TEST FAILED"; exit 1; }
