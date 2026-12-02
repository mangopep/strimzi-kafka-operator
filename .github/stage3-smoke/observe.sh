#!/usr/bin/env bash
# TEMPORARY stage-3 smoke observer (never part of the upstream PR). Samples, read-only, until killed: restarts and termination reasons of the Kafka and
# operator containers, their image IDs, cgroup memory peak and oom_kill counters of the Kafka containers, and host pressure. Never reads Secrets.
# usage: observe.sh <output-file> [image-identities-file]
OUT="${1:?output file}"; IDS="${2:-}"; HERE="$(cd "$(dirname "$0")" && pwd)"; PY="${PYTHON:-python3}"; INTERVAL="${OBSERVE_INTERVAL_SECONDS:-15}"
T=""; command -v timeout >/dev/null 2>&1 && T="timeout 10"
while :; do
  {
    echo "### $(date -u +%FT%TZ) load=$(uptime | sed 's/.*average[s]*: //') memAvailableKiB=$(awk '/^MemAvailable/{print $2}' /proc/meminfo 2>/dev/null)"
    $T kubectl get pods -A -l strimzi.io/kind -o 'jsonpath={range .items[*]}{.metadata.name}{range .status.containerStatuses[*]} [{.name} restarts={.restartCount} lastTerminated={.lastState.terminated.reason}/{.lastState.terminated.exitCode} imageID={.imageID}]{end}{"\n"}{end}' 2>/dev/null
    $T kubectl get pods -A -l strimzi.io/kind=Kafka --no-headers -o custom-columns=:.metadata.namespace,:.metadata.name 2>/dev/null | while read -r ns pod; do
      echo "cgroup $pod $($T kubectl exec -n "$ns" "$pod" -c kafka -- sh -c 'cd /sys/fs/cgroup; echo max=$(cat memory.max) peak=$(cat memory.peak) $(grep oom_kill memory.events | tr "\n" " ")' 2>/dev/null </dev/null)"
    done
  } >> "$OUT" 2>/dev/null
  # the pod JSON goes straight into the extractor, which keeps only names, image references and image IDs
  [ -n "$IDS" ] && $T kubectl get pods -A -o json 2>/dev/null | "$PY" -I "$HERE/image_identity.py" extract >> "$IDS" 2>/dev/null
  sleep "$INTERVAL"
done
