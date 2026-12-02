#!/usr/bin/env bash
# TEMPORARY stage-3 smoke negative controls that need no Kubernetes (never part of the upstream PR).
# Every control that must FAIL is run through expect_fail; the unmodified behaviour must PASS through expect_pass.
# The script exits 0 only if EVERY control behaved as expected AND the expected number of controls was executed.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PY="${PYTHON:-python3}"
EXPECTED_CONTROLS=65
ran=0; bad=0
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

expect_pass() { desc="$1"; shift; ran=$((ran + 1)); if "$@" >"$TMP/out.log" 2>&1; then echo "OK   (passes as it must)  $desc"; else echo "BAD  $desc  <-- unexpectedly FAILED"; sed 's/^/       /' "$TMP/out.log" | tail -8; bad=$((bad + 1)); fi; }
expect_fail() { desc="$1"; shift; ran=$((ran + 1)); if "$@" >"$TMP/out.log" 2>&1; then echo "BAD  $desc  <-- unexpectedly PASSED (the harness would not detect this)"; bad=$((bad + 1)); else echo "OK   (fails as it must)   $desc"; fi; }

# ---- 1. Failsafe checker: skipped / failed / errored / zero / missing tests (7 controls inside the python self-test) ----
ran=$((ran + 7)); "$PY" -I "$HERE/check_failsafe.py" --self-test >"$TMP/out.log" 2>&1 && echo "OK   Failsafe checker detects skipped, failed, errored, zero and missing tests (7 sub-controls)" || { echo "BAD  Failsafe checker self-test"; cat "$TMP/out.log"; bad=$((bad + 7)); }

# ---- 2. approved-image availability gate (6 sub-controls) ----
ran=$((ran + 6)); "$PY" -I "$HERE/check_image_drift.py" --self-test >"$TMP/out.log" 2>&1 && echo "OK   image gate rejects deleted, tampered, wrong-platform and different images (6 sub-controls)" || { echo "BAD  image gate self-test"; cat "$TMP/out.log"; bad=$((bad + 6)); }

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

# a later (fast-forward) commit stays valid; a merge or an unrelated base does not
( cd "$R" && echo again > stage.txt && git commit -q -am followup )
expect_pass "integrity: a later fast-forward commit on top is accepted" bash -c "cd '$R' && '$HERE/verify_integrity.sh' '$BASE' '$TMP/files.txt' '$TMP/blobs.txt' 1"
( cd "$R" && git checkout -q -b side HEAD~1 && echo s > side.txt && git add side.txt && git commit -q -m side && git checkout -q - && git merge -q --no-ff side -m merge )
expect_fail "integrity: a merge commit above the base is refused" bash -c "cd '$R' && '$HERE/verify_integrity.sh' '$BASE' '$TMP/files.txt' '$TMP/blobs.txt' 1"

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
# the runner pins the installation file and verifies running images: give it the real file, a disposable repo and a stub cluster
DEPLOY=packaging/install/cluster-operator/060-Deployment-strimzi-cluster-operator.yaml
REAL_DEPLOY="$HERE/../../$DEPLOY"
mkdir -p "$W/$(dirname "$DEPLOY")"; cp "$REAL_DEPLOY" "$W/$DEPLOY"; git init -q "$W"; touch "$W/.git/STAGE3_DISPOSABLE_CLONE"
"$PY" -I - "$HERE" "$TMP/pods-good.json" "$TMP/pods-bad.json" <<'PYEOF3'
import json, sys
sys.path.insert(0, sys.argv[1])
import approved
images = approved.load(sys.argv[1] + "/expected-images.txt")
def pod(name, container, repo, ref=None):
    ref = ref or repo + "@" + images[repo]["index"]
    return {"metadata": {"namespace": "co-namespace", "name": name}, "spec": {"containers": [{"name": container, "image": ref}]},
            "status": {"containerStatuses": [{"name": container, "imageID": ref}]}}
op, kafka = approved.REPOS
items = [pod("co", "strimzi-cluster-operator", op), pod("eo", "topic-operator", op), pod("eo2", "user-operator", op),
         pod("c-b-0", "kafka", kafka), pod("c-c-1", "kafka", kafka), pod("c-scraper", "x", kafka)]
json.dump({"items": items}, open(sys.argv[2], "w"))
json.dump({"items": items + [pod("odd", "x", kafka, "quay.io/strimzi/kafka:latest-kafka-4.4.0")]}, open(sys.argv[3], "w"))
PYEOF3
stub_cluster() { printf '#!/usr/bin/env bash\ncase "$*" in "get pods -A -o json") cat "%s" ;; esac\n' "$2" > "$1/kubectl"; chmod +x "$1/kubectl"; }
mkdir -p "$TMP/mvn-badimage"; cp "$TMP/mvn-good/mvn" "$TMP/mvn-badimage/mvn"
for d in mvn-fail mvn-empty mvn-good; do stub_cluster "$TMP/$d" "$TMP/pods-good.json"; done
stub_cluster "$TMP/mvn-badimage" "$TMP/pods-bad.json"
# the observer needs a moment to take its first sample
for d in mvn-good mvn-badimage; do sed -i.bak 's/^echo "stub mvn: BUILD SUCCESS"$/sleep 4; echo "stub mvn: BUILD SUCCESS"/' "$TMP/$d/mvn"; done
runner_fails_with() { local stub="$1" out="$2" want="$3" log; log="$(cd "$W" && PATH="$TMP/$stub:$PATH" "$HERE/run_variant.sh" candidate "$out" 2>&1)" && return 1; echo "$log" | grep -q -- "$want"; }
marker_absent() { [ ! -e "$1/VARIANT_SUCCESS" ]; }
expect_pass "runner: Maven exits non-zero is refused for that reason" runner_fails_with mvn-fail "$TMP/o1" "Maven exited with 1"
expect_pass "runner: no success marker after a Maven failure" marker_absent "$TMP/o1"
expect_pass "runner: Maven 'succeeds' but no tests ran is refused for that reason" runner_fails_with mvn-empty "$TMP/o2" "FAILED with [0-9]* problem"
expect_pass "runner: no success marker when nothing ran" marker_absent "$TMP/o2"
expect_pass "runner: clean five-test run produces the success marker" bash -c "cd '$W' && PATH='$TMP/mvn-good:$PATH' '$HERE/run_variant.sh' candidate '$TMP/o3' && [ -e '$TMP/o3/VARIANT_SUCCESS' ]"
expect_pass "runner: an unapproved running image is refused for that reason" runner_fails_with mvn-badimage "$TMP/o4" "running images could not be verified"
expect_pass "runner: no success marker with an unapproved image" marker_absent "$TMP/o4"

# ---- 7. guard of the checkout-rewriting baseline preparation (throwaway repo shaped like the real branch) ----
GR="$TMP/guardrepo"; mkdir -p "$GR"; (
  cd "$GR" && git init -q . && git config user.email t@example.invalid && git config user.name selftest && git config commit.gpgsign false
  while read -r _b path; do case "$path" in *DataBuilder.java) ;; *) mkdir -p "$(dirname "$path")"; echo "upstream main version" > "$path" ;; esac; done < "$HERE/expected-blobs.txt"
  mkdir -p "$(dirname "$DEPLOY")"; cp "$REAL_DEPLOY" "$DEPLOY"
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
echo 'sleep 4' >> "$TMP/mvn-auto/mvn"; chmod +x "$TMP/mvn-auto/mvn"; stub_cluster "$TMP/mvn-auto" "$TMP/pods-good.json"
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
expect_fail "guard: a base that is not an ancestor of HEAD is refused" run_baseline ci_env BASE_SHA=0000000000000000000000000000000000000000
expect_pass "guard: still untouched after all refusals" test "$BEFORE" = "$(state)"
baseline_ok() { [ -e "$1/VARIANT_SUCCESS" ] \
  && [ "$(cat "$GR/systemtest/src/main/java/io/strimzi/systemtest/performance/report/UserOperatorPerformanceReporter.java")" = "upstream main version" ] \
  && [ ! -e "$GR/systemtest/src/main/java/io/strimzi/systemtest/performance/report/BasePerformanceDataBuilder.java" ] \
  && [ ! -e "$GR/systemtest/src/test/java/io/strimzi/systemtest/performance/smoke/PerformanceReportSmokeBuilderST.java" ]; }
ci_baseline_ok() { ( cd "$GR" && env -i PATH="$TMP/mvn-auto:$PATH" HOME="$HOME" PYTHON="$PY" GITHUB_ACTIONS=true RUNNER_ENVIRONMENT=github-hosted GITHUB_REPOSITORY=mangopep/strimzi-kafka-operator GITHUB_REF_NAME=stage3-smoke/x GITHUB_WORKSPACE="$GR" BASE_SHA="$GBASE" bash "$HERE/run_variant.sh" baseline "$TMP/g-ok" ) && baseline_ok "$TMP/g-ok"; }
expect_pass "guard: exact CI context is accepted, reverts the nine files to upstream, removes the builder classes and the builder smoke class" ci_baseline_ok
reset_guard_repo
touch "$GR/.git/STAGE3_DISPOSABLE_CLONE"
expect_pass "guard: a disposable clone explicitly marked by .git/STAGE3_DISPOSABLE_CLONE is accepted" bash -c "cd '$GR' && env -i PATH='$TMP/mvn-auto:$PATH' HOME='$HOME' PYTHON='$PY' BASE_SHA='$GBASE' bash '$HERE/run_variant.sh' baseline '$TMP/g-marker' && [ -e '$TMP/g-marker/VARIANT_SUCCESS' ]"
rm -f "$GR/.git/STAGE3_DISPOSABLE_CLONE"; reset_guard_repo
BEFORE="$(state)"
expect_fail "guard: candidate mode outside CI is refused" bash -c "cd '$GR' && env -i PATH='$TMP/mvn-auto:$PATH' HOME='$HOME' PYTHON='$PY' bash '$HERE/run_variant.sh' candidate '$TMP/g-cand0'"
expect_pass "guard: the refused candidate run left the checkout untouched" test "$BEFORE" = "$(state)"
ci_candidate_only_pins() { ( cd "$GR" && ci_env bash "$HERE/run_variant.sh" candidate "$TMP/g-cand" ) && [ "$(git -C "$GR" diff --name-only HEAD)" = "$DEPLOY" ]; }
expect_pass "guard: candidate mode in CI changes only the installation file" ci_candidate_only_pins
reset_guard_repo
# ---- 8. clean-state gate with stub kubectl; the NotFound text is the one recorded by run 46816641964 ----
mkdir -p "$TMP/cs"; cat > "$TMP/cs/kubectl" <<'EOS'
#!/usr/bin/env bash
n=$(cat "$STUB_DIR/n" 2>/dev/null || echo 0)
crdline="customresourcedefinition.apiextensions.k8s.io/kafkas.kafka.strimzi.io"
notfound='Error from server (NotFound): Unable to list "kafka.strimzi.io/v1, Resource=kafkas": the server could not find the requested resource (get kafkas.kafka.strimzi.io)'
case "$*" in
  "config current-context") [ "$STUB_MODE" = wrongctx ] && echo production-cluster || echo kind-kind-cluster ;;
  "get crd -o name") n=$((n+1)); echo $n > "$STUB_DIR/n"
    case "$STUB_MODE" in
      removed) ;;                                                  # CRDs already removed, as after the first run
      unavailable) echo "The connection to the server 127.0.0.1:6443 was refused" >&2; exit 1 ;;
      forbidden) echo 'Error from server (Forbidden): customresourcedefinitions is forbidden' >&2; exit 1 ;;
      malformed) echo "<html>proxy error</html>" ;;
      race) if [ $n -le 1 ]; then echo "$crdline"; fi ;;
      *) echo "$crdline" ;;
    esac ;;
  "get kafkas.kafka.strimzi.io -A -o name")
    case "$STUB_MODE" in
      stuck) echo "kafka.kafka.strimzi.io/my-cluster" ;;
      clears) if [ $n -le 1 ]; then echo "kafka.kafka.strimzi.io/my-cluster"; fi ;;
      race|notfoundstays|removed) echo "$notfound" >&2; exit 1 ;;
      badlist) echo "garbage output" ;;
    esac ;;
  "get pods -A -l"*) [ "$STUB_MODE" = pods ] && echo "pod/strimzi-cluster-operator-1"; true ;;
  *) true ;;
esac
EOS
chmod +x "$TMP/cs/kubectl"
cs() { mode="$1"; d="$TMP/cs-$mode"; rm -rf "$d"; mkdir -p "$d"; env STUB_DIR="$d" STUB_MODE="$mode" TASK_KIND_CLUSTER=kind-cluster PATH="$TMP/cs:$PATH" CLEAN_TIMEOUT_SECONDS=4 CLEAN_POLL_SECONDS=1 bash "$HERE/assert_clean_cluster.sh" "$mode" "$d.state"; }
fails_with() { local mode="$1" want="$2" out; out="$(cs "$mode" 2>&1)" && return 1; echo "$out" | grep -q -- "$want"; }
expect_pass "clean: CRDs present, no instances" cs empty
expect_pass "clean: CRDs removed after the candidate (the exact situation of the first run)" cs removed
expect_pass "clean: CRD disappears between listing and query, settles on the next poll" cs race
expect_pass "clean: leftover resources that disappear within the bound" cs clears
expect_pass "clean: residual resources are refused, for that reason" fails_with stuck "leftovers after"
expect_pass "clean: residual operator pods are refused" fails_with pods "pod\[name=strimzi-cluster-operator\]"
expect_pass "clean: NotFound for a CRD that is still listed stays a failure" fails_with notfoundstays "cannot be proven"
expect_pass "clean: API unavailable is a failure" fails_with unavailable "was refused"
expect_pass "clean: forbidden is a failure" fails_with forbidden "Forbidden"
expect_pass "clean: malformed CRD list is a failure" fails_with malformed "malformed CRD list"
expect_pass "clean: malformed resource list is a failure" fails_with badlist "malformed output"
expect_pass "clean: unexpected cluster context is refused" fails_with wrongctx "unexpected cluster context"

# ---- 9. failure capture and observer ----
mkdir -p "$TMP/cap"; cat > "$TMP/cap/kubectl" <<'EOS'
#!/usr/bin/env bash
echo "$*" >> "$STUB_DIR/calls"
case "$*" in
  "get pods -A --no-headers"*) echo "co-namespace cluster-x-c-1" ;;
  *"jsonpath={.spec.containers[*].name}"*) echo kafka ;;
  logs*) echo "ssl.keystore.password=hunter2"; printf -- '-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----\n'; exit 0 ;;
  *) echo "Error from server: boom" >&2; exit 1 ;;
esac
EOS
printf '#!/usr/bin/env bash\nexit 1\n' > "$TMP/cap/docker"; chmod +x "$TMP/cap/kubectl" "$TMP/cap/docker"
cap() { env STUB_DIR="$TMP/cap" PATH="$TMP/cap:$PATH" bash "$HERE/capture_failure.sh" "$TMP/capout"; }
expect_pass "capture: exits 0 even when most commands fail" cap
expect_pass "capture: takes previous-container logs and the cgroup data" grep -qE -- "--previous|memory.peak" "$TMP/cap/calls"
expect_fail "capture: never asks Kubernetes for Secrets" grep -qiw -E "secrets?" "$TMP/cap/calls"
expect_fail "capture: never uses describe" grep -qw describe "$TMP/cap/calls"
expect_pass "capture: log content is reduced to counts" grep -rq "OutOfMemoryError=" "$TMP/capout"
expect_fail "capture: password values and private keys do not survive in the output" grep -rqE "hunter2|BEGIN PRIVATE KEY" "$TMP/capout"

# ---- 10. pinning, running-image identity and upload bundle ----
expect_pass "images: pinning, identity and bundle controls" env PYTHONDONTWRITEBYTECODE=1 "$PY" -I "$HERE/selftest_images.py" "$HERE"

echo "-----"
echo "controls executed: $ran (expected $EXPECTED_CONTROLS), unexpected results: $bad"
if [ "$ran" -ne "$EXPECTED_CONTROLS" ]; then echo "SELF-TEST FAILURE: wrong number of controls executed"; exit 1; fi
[ "$bad" -eq 0 ] && { echo "STATIC SELF-TEST PASSED"; exit 0; } || { echo "STATIC SELF-TEST FAILED"; exit 1; }
