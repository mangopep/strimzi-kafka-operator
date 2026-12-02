#!/usr/bin/env bash
# TEMPORARY stage-3 smoke helper (never part of the upstream PR). End-of-job diagnostics: the same allowlisted, read-only snapshot as at failure time.
# Best effort by design: it only collects information and never decides the result of the run.
exec bash "$(dirname "$0")/capture_failure.sh" "${1:?output directory}"
