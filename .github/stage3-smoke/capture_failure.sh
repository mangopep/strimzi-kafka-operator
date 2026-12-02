#!/usr/bin/env bash
# TEMPORARY stage-3 smoke helper (never part of the upstream PR). Read-only snapshot taken AT THE MOMENT of a failure, before cleanup.
# ALLOWLIST ONLY: selected status fields, numbers, and counts of log patterns. No raw logs, no "describe", no event or condition messages, no
# environment variables, no Secrets: none of that is ever written to a file. Command error output is discarded. Best effort: always exits 0.
# usage: capture_failure.sh <output-directory>
OUT="${1:?output directory}"; mkdir -p "$OUT"
T=""; command -v timeout >/dev/null 2>&1 && T="timeout 20"
run() { local name="$1"; shift; { $T "$@" 2>/dev/null || echo "(command failed with exit $?)"; } > "$OUT/$name.txt"; }
date -u +%FT%TZ > "$OUT/captured-at.txt"
run pods kubectl get pods -A -o 'custom-columns=NS:.metadata.namespace,POD:.metadata.name,PHASE:.status.phase,REASON:.status.reason,NODE:.spec.nodeName'
run container-states kubectl get pods -A -o 'jsonpath={range .items[*]}{.metadata.namespace}/{.metadata.name}{range .status.containerStatuses[*]}{"\n  "}{.name} ready={.ready} restarts={.restartCount} waiting={.state.waiting.reason} terminated={.state.terminated.reason}/{.state.terminated.exitCode} lastTerminated={.lastState.terminated.reason}/{.lastState.terminated.exitCode}/signal={.lastState.terminated.signal} at={.lastState.terminated.finishedAt}{end}{"\n"}{end}'
run resources kubectl get pods -A -o 'jsonpath={range .items[*]}{.metadata.namespace}/{.metadata.name}{range .spec.containers[*]} [{.name} requestMemory={.resources.requests.memory} limitMemory={.resources.limits.memory}]{end}{"\n"}{end}'
run events kubectl get events -A --sort-by=.lastTimestamp -o 'custom-columns=LAST:.lastTimestamp,TYPE:.type,REASON:.reason,KIND:.involvedObject.kind,NAME:.involvedObject.name,COUNT:.count'
run strimzi-conditions kubectl get kafka,kafkanodepool,kafkatopic,kafkauser -A -o 'jsonpath={range .items[*]}{.kind}/{.metadata.name}{range .status.conditions[*]} {.type}={.status}({.reason}){end}{"\n"}{end}'
run workloads kubectl get deploy,strimzipodset -A -o wide
run nodes kubectl get nodes -o 'jsonpath={range .items[*]}{.metadata.name} memory={.status.allocatable.memory} cpu={.status.allocatable.cpu}{range .status.conditions[*]} {.type}={.status}{end}{"\n"}{end}'
# log content is read through a pipe and reduced to counts of fixed markers and of exception class names; it is never stored
signatures() {
  awk '/OutOfMemoryError/ {oom++} /Exiting Kafka|Terminating due to|Shutting down/ {stop++} / ERROR / {err++} / WARN / {warn++} /TimeoutException/ {to++}
       { s=$0; while (match(s, /[A-Z][A-Za-z]+(Exception|Error)/)) { c[substr(s, RSTART, RLENGTH)]++; s=substr(s, RSTART+RLENGTH) } }
       END { printf "lines=%d OutOfMemoryError=%d shutdownMarkers=%d ERROR=%d WARN=%d TimeoutException=%d\n", NR, oom, stop, err, warn, to; for (k in c) printf "class %s=%d\n", k, c[k] }'
}
$T kubectl get pods -A --no-headers -o custom-columns=:.metadata.namespace,:.metadata.name 2>/dev/null | grep -vE '^(kube-system|local-path-storage) ' | head -20 | while read -r ns pod; do
  for c in $($T kubectl get pod -n "$ns" "$pod" -o 'jsonpath={.spec.containers[*].name}' 2>/dev/null </dev/null); do
    $T kubectl logs -n "$ns" "$pod" -c "$c" --tail=2000 2>/dev/null </dev/null | signatures > "$OUT/logsig-$pod-$c.txt"
    $T kubectl logs -n "$ns" "$pod" -c "$c" --previous --tail=2000 2>/dev/null </dev/null | signatures > "$OUT/logsig-previous-$pod-$c.txt"
  done
  case "$pod" in *-b-*|*-c-*) $T kubectl exec -n "$ns" "$pod" -c kafka -- sh -c 'cd /sys/fs/cgroup; for f in memory.max memory.current memory.peak memory.events cpu.stat; do echo "== $f"; cat $f; done' 2>/dev/null </dev/null | grep -E '^(== [a-z.]+|[a-z_.]+ [0-9]+|[0-9]+|max)$' > "$OUT/cgroup-$pod.txt" ;; esac
done
run docker-stats docker stats --no-stream --format '{{.Name}} cpu={{.CPUPerc}} mem={{.MemUsage}}'
run host-memory free -m
run host-disk df -h /
run host-load uptime
{ $T sudo -n dmesg 2>/dev/null | grep -oE '(oom-kill|Out of memory|Killed process [0-9]+ \([A-Za-z0-9_.:-]+\))' | tail -40; } > "$OUT/kernel-oom.txt"
exit 0
