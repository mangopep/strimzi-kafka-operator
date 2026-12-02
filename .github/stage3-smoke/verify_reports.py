#!/usr/bin/env python3
"""TEMPORARY stage-3 smoke verification (never part of the upstream PR).

Checks the performance reports written by the REAL BasePerformanceReporter AND the runtime snapshots written by the smoke test from the RUNNING
Entity Operator Pod, and compares candidate with baseline. Three things are always kept apart:

  A  what the running operator ACTUALLY has applied (runtime snapshot read back from Kubernetes)
  B  what was passed to the reporter and therefore appears in the report
  C  what the original backward-compatible contract expects (contract.json)

Every difference between A and B or between B and C must be explained by an entry of "known_deviations" in contract.json, otherwise the check fails.
A documented deviation that is no longer observed ALSO fails, so a changed upstream behaviour can never pass silently.

Independence of the expectations:
  * key TEXT comes from PerformanceConstants.java of the BASELINE revision (--constants);
  * operator parameter names and defaults come from UserOperatorConfig.java / TopicOperatorConfig.java of the BASELINE revision (--operator-config);
  * key ORDER, directory names and relations come from contract.json, written from the legacy call sites and the official tests.

Documented normalisation when comparing candidate with baseline (nothing else is normalised):
  1. the timestamp directory name (yyyy-MM-dd-HH-mm-ss) is ignored, reports are matched by the path below it;
  2. the random cluster name (my-cluster-<hash>) is replaced by <CLUSTER> in the Kafka configuration and in runtime values;
  3. OUT values, metric values, the Entity Operator Pod name and the number of metric samples are NOT compared for equality (they depend on timing).

Exit codes: 0 = every check passed, 1 = at least one check failed, 2 = usage or internal error.
"""
import argparse
import io
import contextlib
import json
import os
import re
import shutil
import sys
import tempfile

TIMESTAMP_DIR = re.compile(r"^\d{4}-\d{2}-\d{2}-\d{2}-\d{2}-\d{2}$")
METRIC_LINE = re.compile(r"^Timestamp= \d{4}-\d{2}-\d{2}-\d{2}-\d{2}-\d{2}-\d{3}, Values= \[.*\]$")
MAIN_FILE = "test-performance-metrics.txt"
CLUSTER_NAME = re.compile(r"my-cluster-[A-Za-z0-9]+")
CHECKS_REPORT_PER_PATH = 7        # exists, directory, key order, IN values, OUT format, Kafka configuration, metrics history
CHECKS_RUNTIME_PER_PATH = 8       # snapshot, applied env, absent env, other operator clean, relations, readiness, Kafka spec, metrics samples
CHECKS_DIFF_PER_PATH = 5          # key sequence, IN values, Kafka configuration, metrics structure, runtime equivalence
PARAM = re.compile(r'new\s+ConfigParameter<[^>]*>\(\s*"([A-Z0-9_]+)"\s*,((?:[^,()]|\([^()]*(?:\([^()]*\))?[^()]*\))+),\s*(?:"([^"]*)"|null|[A-Za-z_.]+)?')


class Results:
    def __init__(self):
        self.passed, self.failed = [], []

    def check(self, name, ok, detail=""):
        (self.passed if ok else self.failed).append(name + (f" [{detail}]" if detail and not ok else ""))
        print(("PASS " if ok else "FAIL ") + name + (f"  [{detail}]" if detail and not ok else ""))
        return ok


def load_constants(path):
    consts = {}
    for name, value in re.findall(r'^\s*String\s+([A-Z0-9_]+)\s*=\s*"((?:[^"\\]|\\.)*)"\s*;', open(path, encoding="utf-8").read(), re.M):
        consts[name] = value.encode().decode("unicode_escape")
    return consts


def load_operator_params(path):
    """name -> default (or None) of every ConfigParameter of an operator, read from the operator source."""
    return {m.group(1): m.group(3) for m in PARAM.finditer(open(path, encoding="utf-8").read())}


def parse_properties(path):
    props = {}
    for line in open(path, encoding="utf-8").read().splitlines():
        if "=" in line:
            k, _, v = line.partition("=")
            props[k] = v
    return props


def runtime_dir(perf_root):
    return os.path.join(os.path.dirname(os.path.normpath(perf_root)), "runtime")


def collect_reports(root):
    reports, problems = {}, []
    if not os.path.isdir(root):
        return reports, [f"report root does not exist: {root}"]
    for dirpath, _dirs, files in os.walk(root):
        if MAIN_FILE in files:
            rel = os.path.relpath(dirpath, root).split(os.sep)
            if not TIMESTAMP_DIR.match(rel[0]) or len(rel) < 2:
                problems.append(f"report outside a timestamp directory: {os.path.relpath(dirpath, root)}")
                continue
            key = "/".join(rel[1:])
            if key in reports:
                problems.append(f"the same report path occurs in two timestamp directories: {key}")
            reports[key] = dirpath
    return reports, problems


def parse_report(path):
    pairs, kafka_lines, in_config = [], [], False
    for raw in open(os.path.join(path, MAIN_FILE), encoding="utf-8").read().splitlines():
        if in_config:
            kafka_lines.append(raw)
        elif raw.endswith("=") and raw.startswith("IN: Kafka Configuration"):
            in_config = True
        elif "= " in raw:
            key, _, value = raw.partition("= ")
            pairs.append((key, value))
        else:
            pairs.append((raw, None))
    return pairs, ("\n".join(kafka_lines) if in_config else None)


def metric_files(path):
    return sorted(f for f in os.listdir(path) if f.endswith(".txt") and f != MAIN_FILE)


def check_out(spec, value):
    if spec == "positive-int":
        return re.fullmatch(r"[1-9][0-9]*", value) is not None
    if spec == "non-negative-int":
        return re.fullmatch(r"[0-9]+", value) is not None
    if spec == "non-negative-number":
        return re.fullmatch(r"[0-9]+(\.[0-9]+)?", value) is not None
    if spec.startswith("equals:"):
        return value == spec[len("equals:"):]
    raise ValueError(f"unknown OUT spec {spec}")


def norm_text(text):
    return None if text is None else "\n".join(CLUSTER_NAME.sub("<CLUSTER>", ln.rstrip()) for ln in text.strip().splitlines())


# ------------------------------------------------------------------------------------------------ runtime verification
def verify_relations(spec, rt, props, values, consts, op_params, variant, name, table):
    """Returns a list of problems; appends one three-way row (A applied / B reported / C expected) per relation to the table."""
    problems = []
    env = {k[len(rt["operator"]) + 5:]: v for k, v in props.items() if k.startswith(rt["operator"] + ".env.")}
    for rel in rt["relations"]:
        key_text = consts[rel["report_key"]]
        b = values.get(key_text)
        c = spec["in_values"].get(rel["report_key"])
        kind, status, a, note = rel["relation"], "MISMATCH", "?", ""
        if kind == "equals_env":
            a = env.get(rel["env"])
            ok = a is not None and a == b and rel["env"] in op_params
            status, a = ("MATCH" if ok else "MISMATCH"), f"{rel['env']}={a}"
        elif kind == "label_default":
            default = op_params.get(rel["env"])
            ok = rel["env"] not in env and default is not None and b == default
            status, a, note = ("MATCH-DEFAULT" if ok else "MISMATCH"), f"{rel['env']} not applied, operator default={default}", "reported value is the operator default, not an applied setting"
        elif kind == "deviation":
            reported_from, applied_other = env.get(rel["reports_value_of_env"]), env.get(rel["but_applied_env"])
            ok = reported_from is not None and b == reported_from and applied_other is not None and applied_other != b
            status, a = ("DOCUMENTED-DEVIATION" if ok else "MISMATCH"), f"{rel['but_applied_env']}={applied_other} but {rel['reports_value_of_env']}={reported_from}"
            note = rel["deviation"] if ok else f"documented deviation {rel['deviation']} is no longer observed or the report changed: update contract.json deliberately"
        elif kind == "documented_ignored_env":
            applied = env.get(rel["env"])
            ok = applied is not None and rel["env"] not in op_params
            status, a = ("DOCUMENTED-DEVIATION" if ok else "MISMATCH"), f"{rel['env']}={applied} applied, but the operator has no such parameter"
            note = rel["deviation"] if ok else f"documented deviation {rel['deviation']} is no longer observed (env missing, or the operator now reads it): update contract.json deliberately"
        elif kind == "equals_workload":
            a = props.get("workload." + rel["workload"])
            ok = a is not None and a == b
            status, a = ("MATCH" if ok else "MISMATCH"), f"workload.{rel['workload']}={a}"
        elif kind == "label":
            ok = b == rel["value"]
            status, a, c = ("LABEL" if ok else "MISMATCH"), "(label only, no runtime counterpart)", rel["value"]
        else:
            raise ValueError(f"unknown relation {kind}")
        if c is not None and b != c and kind != "label":
            status = "MISMATCH"
            note = (note + "; " if note else "") + f"reported {b!r} differs from the contract value {c!r}"
        table.append({"variant": variant, "path": name, "key": key_text, "A": a, "B": b, "C": c, "status": status, "note": note})
        if status == "MISMATCH":
            problems.append(f"{key_text}: A={a} B={b} C={c} {note}")
    return problems


def verify_runtime_path(res, tag, name, spec, rt_root, kafka_section, values, consts, op_params, variant, table, mfiles_by_path):
    rt = spec["runtime"]
    props_path = os.path.join(rt_root, rt["snapshot"] + ".properties")
    yaml_path = os.path.join(rt_root, rt["snapshot"] + ".kafka-spec.yaml")
    have = os.path.isfile(props_path) and os.path.isfile(yaml_path) and os.path.getsize(props_path) > 0 and os.path.getsize(yaml_path) > 0
    res.check(f"{tag}: runtime snapshot present and non-empty", have, f"expected {props_path} and {yaml_path}")
    props = parse_properties(props_path) if have else {}
    env = {k[len(rt["operator"]) + 5:]: v for k, v in props.items() if k.startswith(rt["operator"] + ".env.")}
    other = "to" if rt["operator"] == "uo" else "uo"
    other_env = {k[len(other) + 5:]: v for k, v in props.items() if k.startswith(other + ".env.")}
    wrong = {k: (env.get(k), v) for k, v in rt["applied_env_expected"].items() if env.get(k) != v}
    res.check(f"{tag}: applied operator environment equals what the official test applies", have and not wrong, f"(applied, expected) per name: {wrong}")
    stale = [k for k in rt["absent_env"] if k in env]
    res.check(f"{tag}: variables this phase must NOT have are absent (no stale configuration)", have and not stale, f"present: {stale}")
    leaked = [k for k in rt["forbidden_env_on_other_operator"] if k in other_env]
    res.check(f"{tag}: the other operator runs with defaults", have and not leaked, f"present on {other}: {leaked}")
    problems = verify_relations(spec, rt, props, values, consts, op_params, variant, name, table) if have and values is not None else ["snapshot or report missing"]
    res.check(f"{tag}: reported values are explained by applied configuration, workload or a documented deviation", not problems, "; ".join(problems))
    res.check(f"{tag}: running Entity Operator Pod and Kafka were Ready", have and props.get("eo.podReady") == "true" and props.get("kafka.ready") == "true",
              f"eo.podReady={props.get('eo.podReady')} kafka.ready={props.get('kafka.ready')}")
    snap_yaml = open(yaml_path, encoding="utf-8").read() if have else None
    res.check(f"{tag}: live Kafka spec snapshot equals the Kafka configuration section of the report",
              have and kafka_section is not None and norm_text(snap_yaml) == norm_text(kafka_section))
    samples = props.get("workload.metricsSamples")
    if spec["metrics_history"]:
        lines_ok = bool(mfiles_by_path.get(name)) and samples is not None and samples.isdigit() and int(samples) >= 1
        if lines_ok:
            lines_ok = all(1 <= n <= int(samples) for n in mfiles_by_path[name].values())
        res.check(f"{tag}: metric files are consistent with the recorded number of collected samples", have and lines_ok, f"samples={samples} lines={mfiles_by_path.get(name)}")
    else:
        res.check(f"{tag}: no metrics were recorded where none are expected", have and samples is None)
    return props


def verify_variant(res, label, perf_root, contract, consts, op_params, table):
    reports, problems = collect_reports(perf_root)
    for p in problems:
        res.check(f"{label}: report layout", False, p)
    expected_dirs = {s["directory"] for s in contract["paths"].values()}
    res.check(f"{label}: no unexpected report directories", set(reports) == expected_dirs, f"unexpected={sorted(set(reports) - expected_dirs)} missing={sorted(expected_dirs - set(reports))}")
    rt_root = runtime_dir(perf_root)
    parsed, snapshots, mfiles_by_path = {}, {}, {}
    for name, spec in contract["paths"].items():
        d = reports.get(spec["directory"])
        mfiles_by_path[name] = {f: len([ln for ln in open(os.path.join(d, f), encoding="utf-8").read().splitlines() if ln]) for f in metric_files(d)} if d else {}
    for name, spec in contract["paths"].items():
        tag = f"{label}/{name}"
        d = reports.get(spec["directory"])
        res.check(f"{tag}: report exists", d is not None, f"expected {spec['directory']}")
        res.check(f"{tag}: directory name matches the original contract", d is not None)
        values = None
        if d is None:
            for suffix in ("key order", "IN values", "OUT format", "Kafka configuration", "metrics history"):
                res.check(f"{tag}: {suffix}", False, "report missing")
            kafka = None
        else:
            pairs, kafka = parse_report(d)
            parsed[name] = (pairs, kafka, d)
            values = dict(pairs)
            expected_keys = [consts[k] for k in spec["keys"]] if all(k in consts for k in spec["keys"]) else None
            res.check(f"{tag}: key order", expected_keys is not None and [k for k, _ in pairs] == expected_keys, f"expected={expected_keys} got={[k for k, _ in pairs]}")
            res.check(f"{tag}: IN values", all(values.get(consts.get(k)) == v for k, v in spec["in_values"].items()),
                      f"expected={spec['in_values']} got={ {k: values.get(consts.get(k)) for k in spec['in_values']} }")
            out_ok = all(consts.get(k) in values and values[consts[k]] is not None and check_out(rule, values[consts[k]]) for k, rule in spec["out"].items())
            if out_ok and "latency_order" in spec:
                lv = {k: float(values[consts[k]]) for k in spec["latency_order"]}
                order = [lv[k] for k in spec["latency_order"] if k != "OPERATOR_OUT_AVERAGE_LATENCY"]
                out_ok = order == sorted(order) and lv["OPERATOR_OUT_MIN_LATENCY"] <= lv["OPERATOR_OUT_AVERAGE_LATENCY"] <= lv["OPERATOR_OUT_MAX_LATENCY"]
            res.check(f"{tag}: OUT format", out_ok, f"got={ {k: values.get(consts.get(k)) for k in spec['out']} }")
            kafka_ok = (kafka is not None and kafka.lstrip().startswith("---") and re.search(r"^kafka:", kafka, re.M) is not None
                        and re.search(r"authorization:", kafka) is not None and "Kafka Spec not deployed" not in kafka)
            res.check(f"{tag}: Kafka configuration", kafka_ok, "missing, not a real Kafka spec or 'not deployed' placeholder")
            mfiles = metric_files(d)
            if spec["metrics_history"]:
                good = bool(mfiles)
                for f in mfiles:
                    lines = [ln for ln in open(os.path.join(d, f), encoding="utf-8").read().splitlines() if ln]
                    good = good and bool(lines) and all(METRIC_LINE.match(ln) for ln in lines)
                res.check(f"{tag}: metrics history", good, f"files={mfiles}")
            else:
                res.check(f"{tag}: metrics history", not mfiles, f"unexpected metric files {mfiles}")
        snapshots[name] = verify_runtime_path(res, tag, name, spec, rt_root, kafka, values, consts, op_params, label, table, mfiles_by_path)
    pods = [snapshots.get(n, {}).get("eo.pod") for n in contract["phase_order"]]
    res.check(f"{label}: the Entity Operator was rolled for every phase (distinct Pods: {len(set(p for p in pods if p))}/{len(pods)})",
              all(pods) and len(set(pods)) == len(pods), f"pods={pods}")
    return parsed, snapshots


def verify_differential(res, candidate, baseline, cand_rt, base_rt, contract, consts):
    for name, spec in contract["paths"].items():
        tag = f"diff/{name}"
        if name not in candidate or name not in baseline:
            for suffix in ("key sequence", "IN values", "Kafka configuration", "metrics-history structure", "runtime snapshot equivalence"):
                res.check(f"{tag}: {suffix}", False, "report missing in candidate or baseline")
            continue
        c_pairs, c_kafka, c_dir = candidate[name]
        b_pairs, b_kafka, b_dir = baseline[name]
        res.check(f"{tag}: key sequence identical", [k for k, _ in c_pairs] == [k for k, _ in b_pairs])
        c_in = {k: v for k, v in c_pairs if k.startswith("IN: ")}
        b_in = {k: v for k, v in b_pairs if k.startswith("IN: ")}
        res.check(f"{tag}: IN values identical", c_in == b_in, f"candidate={c_in} baseline={b_in}")
        res.check(f"{tag}: Kafka configuration identical (cluster name normalised)", norm_text(c_kafka) is not None and norm_text(c_kafka) == norm_text(b_kafka))
        res.check(f"{tag}: metrics-history structure identical", metric_files(c_dir) == metric_files(b_dir), f"candidate={metric_files(c_dir)} baseline={metric_files(b_dir)}")
        ignore = ("eo.pod=", "workload.metricsSamples=")
        def lines(root):
            p = os.path.join(root, spec["runtime"]["snapshot"] + ".properties")
            return None if not os.path.isfile(p) else sorted(CLUSTER_NAME.sub("<CLUSTER>", ln) for ln in open(p, encoding="utf-8").read().splitlines() if ln and not ln.startswith(ignore))
        cl, bl = lines(cand_rt), lines(base_rt)
        res.check(f"{tag}: runtime configuration equivalent in baseline and candidate (same applied env, limits and workload facts)", cl is not None and cl == bl,
                  f"only in candidate={sorted(set(cl or []) - set(bl or []))} only in baseline={sorted(set(bl or []) - set(cl or []))}")


def expected_check_count(contract, variants, differential):
    n = len(contract["paths"])
    return 1 + variants * (1 + n * (CHECKS_REPORT_PER_PATH + CHECKS_RUNTIME_PER_PATH) + 1) + (n * CHECKS_DIFF_PER_PATH if differential else 0)


def write_table(path, table, contract):
    out = ["# Runtime configuration (A) versus reported values (B) versus the expected contract (C)", "",
           "A = applied in the running Entity Operator Pod, read back from Kubernetes. B = what the report contains. C = the backward-compatible contract value.", "",
           "| variant | path | report key | A: applied / evidence | B: reported | C: expected | status |", "|---|---|---|---|---|---|---|"]
    for r in table:
        out.append(f"| {r['variant']} | {r['path']} | {r['key']} | {r['A']} | {r['B']} | {r['C'] if r['C'] is not None else ''} | {r['status']}{' - ' + r['note'] if r['note'] else ''} |")
    out += ["", "## Documented pre-existing deviations (everything else must match)"]
    out += [f"- **{d['id']}** ({d['kind']}): {d['description']}" for d in contract["known_deviations"]]
    open(path, "w", encoding="utf-8").write("\n".join(out) + "\n")


def run(contract, consts, op_params, candidate_root, baseline_root, table_out=None):
    res, table = Results(), []
    needed = {rel["env"] for p in contract["paths"].values() for rel in p["runtime"]["relations"] if rel["relation"] in ("equals_env", "label_default")}
    needed |= {rel[k] for p in contract["paths"].values() for rel in p["runtime"]["relations"] if rel["relation"] == "deviation" for k in ("reports_value_of_env", "but_applied_env")}
    res.check("every environment variable the contract relies on is a real operator parameter in the baseline source", needed <= set(op_params), f"unknown: {sorted(needed - set(op_params))}")
    cand, cand_snaps = verify_variant(res, "candidate", candidate_root, contract, consts, op_params, table)
    base = None
    if baseline_root:
        base, _ = verify_variant(res, "baseline", baseline_root, contract, consts, op_params, table)
        verify_differential(res, cand, base, runtime_dir(candidate_root), runtime_dir(baseline_root), contract, consts)
    expected = expected_check_count(contract, 2 if baseline_root else 1, bool(baseline_root))
    total = len(res.passed) + len(res.failed)
    res.check("vacuous-run guard: every expected check was executed", total == expected, f"ran={total} expected={expected}")
    if table_out:
        write_table(table_out, table, contract)
    return res


# ------------------------------------------------------------------------------------------------ negative controls
def copy_variant(src_perf):
    tmp = tempfile.mkdtemp(prefix="stage3-selftest-")
    perf, rt = os.path.join(tmp, "variant", "performance"), os.path.join(tmp, "variant", "runtime")
    shutil.copytree(src_perf, perf)
    shutil.copytree(runtime_dir(src_perf), rt)
    return tmp, perf, rt


def rep(root, fragment):
    reports, _ = collect_reports(root)
    return next(v for k, v in reports.items() if fragment in k)


def edit(path, fn):
    text = open(path, encoding="utf-8").read()
    open(path, "w", encoding="utf-8").write(fn(text))


def set_prop(rt, snap, key, value):
    p = os.path.join(rt, snap + ".properties")
    def fn(text):
        lines = [ln for ln in text.split("\n") if not ln.startswith(key + "=")]
        return "\n".join(lines + ([f"{key}={value}"] if value is not None else []))
    edit(p, fn)


REPORT_CONTROLS = [
    ("missing report", lambda p, r: shutil.rmtree(rep(p, "scalabilityUseCase/users-10"))),
    ("wrong attribute order", lambda p, r: edit(os.path.join(rep(p, "capacityUseCase/users--tp"), MAIN_FILE), lambda t: "\n".join([t.split("\n")[1], t.split("\n")[0]] + t.split("\n")[2:]))),
    ("incorrect report path", lambda p, r: os.rename(rep(p, "capacityUseCase/max-batch"), rep(p, "capacityUseCase/max-batch") + "-wrong")),
    ("missing Kafka configuration", lambda p, r: edit(os.path.join(rep(p, "scalabilityUseCase/max-batch"), MAIN_FILE), lambda t: t[:t.index("IN: Kafka Configuration")] + "IN: Kafka Configuration=\nKafka Spec not deployed or Kafka resource not found.")),
    ("missing metrics history where required", lambda p, r: [os.remove(os.path.join(rep(p, "latencyUseCase"), f)) for f in metric_files(rep(p, "latencyUseCase"))]),
    ("wrong IN value", lambda p, r: edit(os.path.join(rep(p, "capacityUseCase/users--tp"), MAIN_FILE), lambda t: t.replace("IN: USER_OPERATIONS_THREAD_POOL_SIZE= 50", "IN: USER_OPERATIONS_THREAD_POOL_SIZE= 4"))),
    ("malformed OUT value", lambda p, r: edit(os.path.join(rep(p, "capacityUseCase/max-batch"), MAIN_FILE), lambda t: t.replace("OUT: Successful KafkaTopics Created= 10", "OUT: Successful KafkaTopics Created= x"))),
]
RUNTIME_CONTROLS = [  # each runs CANDIDATE-ONLY, so only the runtime checks can catch it
    ("ORIGINAL BLOCKER: scalability reports 1024 but 10000 is applied", lambda p, r: set_prop(r, "uo_scalability", "uo.env.STRIMZI_WORK_QUEUE_SIZE", "10000")),
    ("latency reports 4096 but the operator runs with the default (variable not applied)", lambda p, r: set_prop(r, "uo_latency", "uo.env.STRIMZI_WORK_QUEUE_SIZE", None)),
    ("stale capacity configuration left behind in the scalability phase", lambda p, r: set_prop(r, "uo_scalability", "uo.env.STRIMZI_CONTROLLER_THREAD_POOL_SIZE", "50")),
    ("the other operator is not at defaults (Topic Operator tuned in a User Operator phase)", lambda p, r: set_prop(r, "uo_latency", "to.env.STRIMZI_MAX_QUEUE_SIZE", "5")),
    ("documented UO thread-pool deviation silently disappears (applied value equals reported)", lambda p, r: set_prop(r, "uo_capacity", "uo.env.STRIMZI_USER_OPERATIONS_THREAD_POOL_SIZE", "50")),
    ("documented TO linger deviation disappears (official variable not applied)", lambda p, r: set_prop(r, "to_capacity", "to.env.MAX_BATCH_LINGER_MS", None)),
    ("TO reports linger 100 but the real variable is 500", lambda p, r: set_prop(r, "to_capacity", "to.env.STRIMZI_MAX_BATCH_LINGER_MS", "500")),
    ("Entity Operator Pod not ready", lambda p, r: set_prop(r, "uo_capacity", "eo.podReady", "false")),
    ("Kafka not Ready", lambda p, r: set_prop(r, "to_scalability", "kafka.ready", "false")),
    ("no roll: the same Pod serves two phases", lambda p, r: set_prop(r, "uo_scalability", "eo.pod", open(os.path.join(r, "uo_capacity.properties")).read().split("\n")[0].split("=", 1)[1])),
    ("live Kafka spec snapshot differs from the report", lambda p, r: edit(os.path.join(r, "uo_latency.kafka-spec.yaml"), lambda t: t.replace('version: "4.4.0"', 'version: "4.3.0"'))),
    ("live resources counted by the cluster differ from the reported creations", lambda p, r: set_prop(r, "uo_capacity", "workload.liveResourcesBeforeCleanup", "9")),
    ("metric files hold more lines than samples were recorded", lambda p, r: set_prop(r, "uo_capacity", "workload.metricsSamples", "1")),
    ("runtime snapshot file missing", lambda p, r: os.remove(os.path.join(r, "to_capacity.properties"))),
    ("reported number of topics differs from the workload", lambda p, r: set_prop(r, "to_scalability", "workload.topicsRequested", "3")),
]


def self_test(contract, consts, op_params, candidate_root, baseline_root):
    ok = True
    print("=== self-test: positive control (unmodified reports and runtime snapshots must PASS) ===")
    pos = run(contract, consts, op_params, candidate_root, baseline_root)
    if pos.failed:
        print("SELF-TEST FAILURE: unmodified data did not pass")
        ok = False
    suites = [("report", REPORT_CONTROLS, baseline_root), ("runtime", RUNTIME_CONTROLS, None)]
    for kind, controls, base in suites:
        for name, mutate in controls:
            tmp, perf, rt = copy_variant(candidate_root)
            try:
                print(f"=== self-test: {kind} negative control '{name}' (must FAIL) ===")
                mutate(perf, rt)
                with contextlib.redirect_stdout(io.StringIO()):
                    neg = run(contract, consts, op_params, perf, base)
                detected = bool(neg.failed)
                print(("DETECTED " if detected else "NOT DETECTED ") + name + ("" if detected else "  <-- the harness would have missed this"))
                ok = ok and detected
            finally:
                shutil.rmtree(tmp, ignore_errors=True)
    if baseline_root:   # a baseline whose environment differs from the candidate's must be caught by the differential checks
        tmp, perf, rt = copy_variant(baseline_root)
        try:
            print("=== self-test: differential negative control 'baseline ran with a different operator environment' (must FAIL) ===")
            set_prop(rt, "uo_scalability", "uo.env.STRIMZI_BATCH_MAXIMUM_BLOCK_SIZE", "999")
            with contextlib.redirect_stdout(io.StringIO()):
                neg = run(contract, consts, op_params, candidate_root, perf)
            detected = any("runtime configuration equivalent" in f for f in neg.failed)
            print(("DETECTED " if detected else "NOT DETECTED ") + "baseline/candidate environment difference")
            ok = ok and detected
        finally:
            shutil.rmtree(tmp, ignore_errors=True)
    print("SELF-TEST " + ("PASSED" if ok else "FAILED"))
    return 0 if ok else 1


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--contract", required=True)
    ap.add_argument("--constants", required=True, help="PerformanceConstants.java of the BASELINE revision")
    ap.add_argument("--operator-config", nargs=2, metavar=("USER_OPERATOR_CONFIG", "TOPIC_OPERATOR_CONFIG"), required=True,
                    help="UserOperatorConfig.java and TopicOperatorConfig.java of the BASELINE revision")
    ap.add_argument("--candidate", required=True)
    ap.add_argument("--baseline")
    ap.add_argument("--table-out")
    ap.add_argument("--self-test", action="store_true")
    a = ap.parse_args()
    try:
        contract = json.load(open(a.contract))
        consts = load_constants(a.constants)
        uo_params, to_params = load_operator_params(a.operator_config[0]), load_operator_params(a.operator_config[1])
        if len(uo_params) < 20 or len(to_params) < 20:   # each file must yield its own parameters: a pooled count could hide one truncated file
            print(f"INTERNAL ERROR: parsed {len(uo_params)} User Operator and {len(to_params)} Topic Operator parameters (each needs at least 20): the source format may have changed")
            return 2
        op_params = {**uo_params, **to_params}
        needed = {k for p in contract["paths"].values() for k in list(p["keys"]) + list(p["in_values"]) + list(p["out"])}
        needed |= {rel["report_key"] for p in contract["paths"].values() for rel in p["runtime"]["relations"]}
        missing = sorted(k for k in needed if k not in consts)
        if missing:
            print(f"INTERNAL ERROR: constants not found in PerformanceConstants.java: {missing}")
            return 2
        if a.self_test:
            return self_test(contract, consts, op_params, a.candidate, a.baseline)
        res = run(contract, consts, op_params, a.candidate, a.baseline, a.table_out)
    except Exception as e:  # noqa: BLE001 - any internal error must be a nonzero exit, never a silent pass
        print(f"INTERNAL ERROR: {type(e).__name__}: {e}")
        return 2
    print(f"SUMMARY: passed={len(res.passed)} failed={len(res.failed)}")
    return 1 if res.failed else 0


if __name__ == "__main__":
    sys.exit(main())
