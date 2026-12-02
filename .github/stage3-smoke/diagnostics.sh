#!/usr/bin/env bash
# TEMPORARY stage-3 smoke helper (never part of the upstream PR). Best effort by design: it only collects information and never decides
# the result of the run. Secrets are never requested: only named, non-secret resource kinds are listed and test logs are limited to *.log.
OUT="${1:?output directory}"
mkdir -p "$OUT"
run() { name="$1"; shift; { echo "\$ $*"; "$@"; } > "$OUT/$name.txt" 2>&1 || echo "(command exited with $?)" >> "$OUT/$name.txt"; }
run nodes kubectl get nodes -o wide
run pods kubectl get pods -A -o wide
run workloads kubectl get deploy,sts,svc,pvc -A -o wide
run strimzi-resources kubectl get kafka,kafkanodepool,kafkatopic,kafkauser,strimzipodset -A -o wide
run events kubectl get events -A --sort-by=.lastTimestamp
run describe-not-ready-pods bash -c 'kubectl get pods -A --no-headers | awk "\$4 != \"Running\" && \$4 != \"Completed\" {print \$1\" \"\$2}" | while read ns p; do kubectl describe pod -n "$ns" "$p"; done'
run operator-logs bash -c 'for ns in $(kubectl get ns --no-headers -o custom-columns=:.metadata.name); do kubectl logs -n "$ns" --all-containers --tail=300 -l "strimzi.io/kind in (cluster-operator,Kafka)" --prefix 2>/dev/null; done'
run docker-ps docker ps -a
run host-memory free -m
run host-disk df -h
if [ -n "${TEST_LOG_DIR:-}" ] && [ -d "$TEST_LOG_DIR" ]; then
  mkdir -p "$OUT/test-logs"
  find "$TEST_LOG_DIR" -type f -name '*.log' ! -ipath '*secret*' -size -5M | head -100 | while read -r f; do cp "$f" "$OUT/test-logs/$(echo "$f" | tr '/' '_')"; done
fi
exit 0
