# Stage 3 smoke verification (TEMPORARY, fork branch only)

Never part of the upstream PR #13395. It lives on a `stage3-smoke/**` branch of `mangopep/strimzi-kafka-operator`.

## What it is
A reduced, real-Kubernetes smoke test of the performance-report chain: a kind cluster, the Strimzi Cluster Operator, one Kafka broker and one
controller, the User and Topic Operators, real KafkaUsers and KafkaTopics, real operator metrics, the real `BasePerformanceReporter` writer and
real report files. The same workload runs twice in one job: BASELINE (legacy attribute maps of upstream main) and CANDIDATE (the new builders).

## What it is NOT
It does not execute the official performance tests or their call sites. The two smoke variants contain copies of the official report chains.
Capacity is two batches of five resources instead of "create until failure", scalability and latency use tiny sizes, Kafka has one broker.
Timing values are never compared for equality. It does not replace the maintainers' performance pipeline.

## Files
| File | Purpose |
|------|---------|
| `../workflows/stage3-smoke.yml` | the workflow (push to `stage3-smoke/**` only) |
| `verify_integrity.sh`, `expected-*.txt` | proves the tested tree is upstream main + exactly the nine reviewed PR files (git blob hashes) |
| `preflight.sh` | runner gates: CPU, available memory, free disk, checked before any Kubernetes install or image pull |
| `wait_ready.sh` | bounded Kubernetes readiness gate |
| `check_image_drift.py` | approved image digests must be retrievable by digest for linux/amd64 |
| `run_variant.sh` | runs Maven/Failsafe for one variant, writes the success marker only if all five tests ran cleanly. The baseline mode rewrites the checkout, so it REFUSES to run outside the ephemeral GitHub-hosted worktree of `mangopep/strimzi-kafka-operator` on a `stage3-smoke/*` branch |
| `check_failsafe.py` | exactly five tests, no failure, error or skip |
| `verify_reports.py`, `contract.json` | report contract checks and candidate-versus-baseline comparison |
| `selftest_static.sh` | negative controls that need no Kubernetes |
| `diagnostics.sh` | failure diagnostics without secrets |
| `assert_clean_cluster.sh` | proves no Strimzi resources or pods exist before each variant starts (bounded wait, fails if anything is left) |

## Resource reasoning (standard ubuntu-24.04, public repository: 4 vCPU, 16 GB RAM, 14 GB SSD per GitHub's documentation)
- memory: roughly 6-8 GiB in use (kind about 1.5 GiB, Cluster Operator 0.4, broker 0.5, controller 0.3, two operators 0.5, scraper, Maven and the test JVM 1.5-2).
  The gate requires 10 GiB available.
- disk: roughly 6-7 GiB (kind node image about 1.1 GiB unpacked, operator about 0.6, Kafka about 1, test clients about 0.5, Maven repository about 1.5, build output about 1).
  The gate requires 10 GiB free. Nothing is deleted to make room: if the gate fails, the exact numbers are in the log.
- one worker node only: kind nodes are containers on the same host and do not add CPU or memory.

## Truthful configuration: three things are always kept apart
Before EACH phase the smoke test applies the operator environment of the corresponding official test to the live Entity Operator, waits for the roll and
for readiness, and then writes a runtime snapshot (`runtime/<phase>.properties` and `.kafka-spec.yaml`) read from the RUNNING Entity Operator Pod:
its name, readiness, the plain environment of both operator containers, memory limits, and workload facts (for example how many KafkaUsers the cluster
really held). `verify_reports.py` then compares **A** what is actually applied, **B** what was passed to the reporter, and **C** the backward-compatible
contract value, and writes the table `runtime-vs-report.md`. A reported value is only described as "applied" if A confirms it.

Known pre-existing deviations (registered in `contract.json`, verified to hold, and failing if they stop holding):
- `UO_CAPACITY_THREAD_POOL_MAPPING`: the User Operator capacity report puts the controller thread pool size under the user-operations key.
- `TO_BATCH_LINGER_ENV_NAME`: the official Topic Operator tests set `MAX_BATCH_LINGER_MS`, which the operator does not read (`STRIMZI_MAX_BATCH_LINGER_MS`).

## Images
Only the two images in `expected-images.txt` may run, by digest. `check_image_drift.py` proves they are retrievable for linux/amd64, `pin_images.py`
rewrites the installation file in the CI checkout, and `image_identity.py` verifies what actually ran. The source commit of these images is unknown.

## Failure evidence and what is uploaded
At failure time and at the end of the job only allowlisted status fields, numbers and log-pattern counts are collected (no raw logs, no describe,
no messages). Only the directory built by `make_bundle.py` is uploaded; if its credential scan finds anything, nothing is uploaded and the job fails.
