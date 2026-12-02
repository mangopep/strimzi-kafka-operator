#!/usr/bin/env bash
# TEMPORARY stage-3 smoke check (never part of the upstream PR).
# Bounded Kubernetes readiness gate. Any failure or timeout is a nonzero exit. Logs the facts the evidence needs.
set -euo pipefail
READY_TIMEOUT="${READY_TIMEOUT:-180s}"
echo "--- Kubernetes version"; kubectl version
echo "--- waiting (bounded: $READY_TIMEOUT) for every node to be Ready"
kubectl wait --for=condition=Ready node --all --timeout="$READY_TIMEOUT"
echo "--- API server readiness"; kubectl get --raw='/readyz'; echo
echo "--- nodes"; kubectl get nodes -o wide
echo "--- allocatable resources per node (kind nodes are containers on the SAME host: these numbers are NOT additional capacity)"
kubectl get nodes -o custom-columns='NAME:.metadata.name,CPU:.status.allocatable.cpu,MEMORY:.status.allocatable.memory'
workers="$(kubectl get nodes --no-headers | grep -vc 'control-plane' || true)"
[ "$workers" -ge 1 ] || { echo "READINESS FAILURE: no worker node found" >&2; exit 1; }
echo "READY OK: $workers worker node(s)"
