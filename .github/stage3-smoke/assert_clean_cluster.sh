#!/usr/bin/env bash
# TEMPORARY stage-3 smoke check (never part of the upstream PR).
# Proves that the cluster holds no Strimzi resources and no Strimzi pods before a variant starts, so that baseline and candidate begin from an equivalent
# clean state. It polls for a bounded time (the framework removes resources asynchronously) and FAILS if anything is left. It only reads.
# usage: assert_clean_cluster.sh <label> <state-output-file>
set -uo pipefail
LABEL="${1:?label}"; OUT="${2:?state output file}"
TIMEOUT="${CLEAN_TIMEOUT_SECONDS:-180}"; INTERVAL="${CLEAN_POLL_SECONDS:-5}"
KINDS="kafka kafkanodepool kafkatopic kafkauser kafkaconnect kafkaconnector kafkamirrormaker2 kafkabridge kafkarebalance strimzipodset"
SELECTORS="strimzi.io/kind name=strimzi-cluster-operator app=strimzi"

leftovers() {   # prints one line per leftover resource; returns 2 on an unexpected kubectl error
  local k out rc
  for k in $KINDS; do
    out="$(kubectl get "$k" -A --no-headers 2>&1)"; rc=$?
    if [ $rc -ne 0 ]; then
      if echo "$out" | grep -q "doesn't have a resource type"; then continue; fi   # the CRD is not installed yet: there can be no instances
      echo "kubectl get $k failed: $out" >&2; return 2
    fi
    echo "$out" | grep -v '^No resources found' | sed "s/^/$k: /"
  done
  for k in $SELECTORS; do
    out="$(kubectl get pods -A -l "$k" --no-headers 2>&1)"; rc=$?
    [ $rc -eq 0 ] || { echo "kubectl get pods -l $k failed: $out" >&2; return 2; }
    echo "$out" | grep -v '^No resources found' | sed "s/^/pod[$k]: /"
  done
  return 0
}

deadline=$(( $(date +%s) + TIMEOUT )); found=""
while :; do
  found="$(leftovers)"; rc=$?
  if [ $rc -eq 2 ]; then echo "CLEAN-STATE FAILURE ($LABEL): kubectl could not be read, so cleanliness cannot be proven" >&2; exit 1; fi
  [ -z "$found" ] && break
  [ "$(date +%s)" -lt "$deadline" ] || { echo "CLEAN-STATE FAILURE ($LABEL): leftovers after ${TIMEOUT}s:" >&2; echo "$found" >&2; exit 1; }
  echo "waiting for leftovers to disappear ($LABEL): $(echo "$found" | wc -l | tr -d ' ') item(s)"; sleep "$INTERVAL"
done
{ echo "# clean-state evidence for: $LABEL ($(date -u +%FT%TZ))"; echo "## namespaces"; kubectl get ns -o name 2>&1 | sort; echo "## strimzi CRDs"; kubectl get crd -o name 2>&1 | grep -i strimzi | sort; } > "$OUT" 2>&1 || true
echo "CLEAN STATE OK ($LABEL): no Strimzi resources or pods"
