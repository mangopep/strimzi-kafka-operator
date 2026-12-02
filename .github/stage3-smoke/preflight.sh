#!/usr/bin/env bash
# TEMPORARY stage-3 smoke check (never part of the upstream PR).
# Measures the real runner and refuses to continue (exit 1) BEFORE any Kubernetes install or image pull if it is too small.
# This script is read-only: it never deletes anything. The thresholds follow from the estimates in README.md and can be overridden
# through MIN_* only to run the negative controls.
set -euo pipefail
MIN_CPUS="${MIN_CPUS:-4}"
MIN_MEM_AVAILABLE_MIB="${MIN_MEM_AVAILABLE_MIB:-10240}"
MIN_DISK_FREE_GIB="${MIN_DISK_FREE_GIB:-10}"
MEMINFO="${PREFLIGHT_MEMINFO:-/proc/meminfo}"
DISK_PATH="${PREFLIGHT_DISK_PATH:-/}"

cpus="$(getconf _NPROCESSORS_ONLN)"
mem_avail_kib="$(awk '/^MemAvailable:/ {print $2}' "$MEMINFO")"
mem_total_kib="$(awk '/^MemTotal:/ {print $2}' "$MEMINFO")"
[ -n "$mem_avail_kib" ] || { echo "PREFLIGHT FAILURE: cannot read MemAvailable from $MEMINFO" >&2; exit 1; }
mem_avail_mib=$((mem_avail_kib / 1024))
disk_free_kib="$(df -Pk "$DISK_PATH" | awk 'NR==2 {print $4}')"
disk_free_gib=$((disk_free_kib / 1024 / 1024))

echo "runner: cpus=$cpus memTotalMiB=$((mem_total_kib / 1024)) memAvailableMiB=$mem_avail_mib diskFreeGiB($DISK_PATH)=$disk_free_gib"
echo "gates:  cpus>=$MIN_CPUS memAvailableMiB>=$MIN_MEM_AVAILABLE_MIB diskFreeGiB>=$MIN_DISK_FREE_GIB"
df -h "$DISK_PATH" || true
# read-only diagnostics so that any later, separately approved cleanup can be based on exact numbers
for d in /usr/share/dotnet /usr/local/lib/android /opt/ghc /opt/hostedtoolcache /var/lib/docker; do
  [ -d "$d" ] && du -xsh "$d" 2>/dev/null || true
done

status=0
[ "$cpus" -ge "$MIN_CPUS" ] || { echo "PREFLIGHT FAILURE: only $cpus CPUs, need $MIN_CPUS" >&2; status=1; }
[ "$mem_avail_mib" -ge "$MIN_MEM_AVAILABLE_MIB" ] || { echo "PREFLIGHT FAILURE: only $mem_avail_mib MiB memory available, need $MIN_MEM_AVAILABLE_MIB" >&2; status=1; }
[ "$disk_free_gib" -ge "$MIN_DISK_FREE_GIB" ] || { echo "PREFLIGHT FAILURE: only $disk_free_gib GiB free on $DISK_PATH, need $MIN_DISK_FREE_GIB" >&2; status=1; }
[ "$status" = 0 ] && echo "PREFLIGHT OK"
exit "$status"
