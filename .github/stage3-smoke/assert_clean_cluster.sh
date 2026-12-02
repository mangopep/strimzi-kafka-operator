#!/usr/bin/env bash
# TEMPORARY stage-3 smoke check (never part of the upstream PR).
# Proves that the task-owned cluster holds no Strimzi resources or pods before a variant starts. It only reads.
#  * the cluster identity is verified first (current context must be kind-$TASK_KIND_CLUSTER);
#  * which Strimzi CRDs exist is read from the CRD list. An absent CRD means that no instance of it can exist, so that kind is NOT queried
#    (no error message is ever interpreted as "absent": the first run showed that the wording differs once a CRD has been removed);
#  * every query of an existing kind must succeed and print well-formed names; API, authorization and parsing errors are never "clean".
# It polls for a bounded time (removal is asynchronous) and fails with the last reason.
# usage: assert_clean_cluster.sh <label> <state-output-file>
set -uo pipefail
LABEL="${1:?label}"; OUT="${2:?state output file}"
TIMEOUT="${CLEAN_TIMEOUT_SECONDS:-180}"; INTERVAL="${CLEAN_POLL_SECONDS:-5}"
SELECTORS="strimzi.io/kind name=strimzi-cluster-operator app=strimzi"
fail() { echo "CLEAN-STATE FAILURE ($LABEL): $*"; exit 1; }

EXPECTED_CONTEXT="kind-${TASK_KIND_CLUSTER:?TASK_KIND_CLUSTER must name the task-owned cluster}"
context="$(kubectl config current-context 2>/dev/null)" || fail "cannot read the current kubectl context"
[ "$context" = "$EXPECTED_CONTEXT" ] || fail "unexpected cluster context '$context' (expected $EXPECTED_CONTEXT)"

ERR="$(mktemp)"; trap 'rm -f "$ERR"' EXIT
# prints one line per leftover; returns 2 with the reason on stdout if the state cannot be established
leftovers() {
  local crds line crd out sel
  crds="$(kubectl get crd -o name 2>"$ERR")" || { echo "listing CRDs failed: $(head -2 "$ERR")"; return 2; }
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    [[ "$line" =~ ^customresourcedefinition\.apiextensions\.k8s\.io/[a-z0-9.-]+$ ]] || { echo "malformed CRD list line: $line"; return 2; }
  done <<<"$crds"
  while IFS= read -r crd; do
    [ -n "$crd" ] || continue
    out="$(kubectl get "$crd" -A -o name 2>"$ERR")" || { echo "listing $crd failed: $(head -2 "$ERR")"; return 2; }
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      [[ "$line" =~ ^[a-z0-9.-]+/[a-z0-9.-]+$ ]] || { echo "malformed output for $crd: $line"; return 2; }
      echo "resource: $line"
    done <<<"$out"
  done <<<"$(echo "$crds" | sed 's#^customresourcedefinition\.apiextensions\.k8s\.io/##' | grep -E '\.strimzi\.io$')"
  for sel in $SELECTORS; do
    out="$(kubectl get pods -A -l "$sel" -o name 2>"$ERR")" || { echo "listing pods ($sel) failed: $(head -2 "$ERR")"; return 2; }
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      [[ "$line" =~ ^pod/[a-z0-9.-]+$ ]] || { echo "malformed pod output: $line"; return 2; }
      echo "pod[$sel]: $line"
    done <<<"$out"
  done
  return 0
}

deadline=$(( $(date +%s) + TIMEOUT ))
while :; do
  found="$(leftovers)"; rc=$?
  [ $rc -eq 0 ] && [ -z "$found" ] && break
  if [ "$(date +%s)" -ge "$deadline" ]; then
    [ $rc -eq 0 ] && fail "leftovers after ${TIMEOUT}s: $(echo "$found" | tr '\n' ' ')"
    fail "cleanliness cannot be proven after ${TIMEOUT}s: $found"
  fi
  echo "waiting ($LABEL, rc=$rc): $(echo "$found" | head -3 | tr '\n' ' ')"; sleep "$INTERVAL"
done
{ echo "# clean-state evidence for: $LABEL ($(date -u +%FT%TZ))"; echo "context: $context"; echo "## namespaces"; kubectl get ns -o name 2>&1 | sort; echo "## strimzi CRDs"; kubectl get crd -o name 2>&1 | grep -i strimzi | sort; } > "$OUT" 2>&1 || true
echo "CLEAN STATE OK ($LABEL): no Strimzi resources or pods"
