#!/usr/bin/env python3
"""TEMPORARY stage-3 smoke check (never part of the upstream PR).

Fails (exit 1) unless the Failsafe report of one test class shows EXACTLY the expected test cases, all executed, with no
failure, error or skip. This guards against the classic false success of a build that ran zero or skipped tests.
Exit codes: 0 = ok, 1 = problem found, 2 = usage or internal error.
"""
import argparse
import os
import shutil
import sys
import tempfile
import xml.etree.ElementTree as ET


def check(reports_dir, fqcn, expected):
    problems = []
    suite_path = os.path.join(reports_dir, f"TEST-{fqcn}.xml")
    if not os.path.isfile(suite_path):
        return [f"missing Failsafe report {suite_path}"]
    suite = ET.parse(suite_path).getroot()
    counts = {k: int(suite.get(k, "0")) for k in ("tests", "failures", "errors", "skipped")}
    if counts["tests"] != len(expected):
        problems.append(f"expected {len(expected)} tests but the report says {counts['tests']}")
    for k in ("failures", "errors", "skipped"):
        if counts[k] != 0:
            problems.append(f"{k}={counts[k]}")
    cases = suite.findall("testcase")
    for name in expected:
        found = [c for c in cases if c.get("name", "").startswith(name)]
        if len(found) != 1:
            problems.append(f"test case '{name}' found {len(found)} times")
            continue
        for tag in ("failure", "error", "skipped", "flakyFailure", "rerunFailure"):
            if found[0].find(tag) is not None:
                problems.append(f"test case '{name}' has <{tag}>")
    extra = [c.get("name") for c in cases if not any(c.get("name", "").startswith(n) for n in expected)]
    if extra:
        problems.append(f"unexpected test cases: {extra}")
    summary_path = os.path.join(reports_dir, "failsafe-summary.xml")
    if os.path.isfile(summary_path):
        summary = ET.parse(summary_path).getroot()
        completed = int(summary.findtext("completed", "0"))
        if completed != len(expected):
            problems.append(f"failsafe-summary completed={completed}, expected {len(expected)}")
        for k in ("errors", "failures", "skipped"):
            if int(summary.findtext(k, "0")) != 0:
                problems.append(f"failsafe-summary {k}={summary.findtext(k)}")
        if summary.get("result") not in (None, "", "0"):
            problems.append(f"failsafe-summary result={summary.get('result')}")
    else:
        problems.append("missing failsafe-summary.xml")
    return problems


def write_fixture(directory, fqcn, names, tests=None, failures=0, errors=0, skipped=0, mark=None, summary_completed=None):
    os.makedirs(directory, exist_ok=True)
    tests = len(names) if tests is None else tests
    cases = ""
    for n in names:
        inner = f"<{mark}/>" if mark and n == names[0] else ""
        cases += f'<testcase name="{n}()" classname="{fqcn}" time="1">{inner}</testcase>'
    open(os.path.join(directory, f"TEST-{fqcn}.xml"), "w").write(
        f'<testsuite name="{fqcn}" tests="{tests}" failures="{failures}" errors="{errors}" skipped="{skipped}">{cases}</testsuite>')
    done = len(names) if summary_completed is None else summary_completed
    open(os.path.join(directory, "failsafe-summary.xml"), "w").write(
        f'<failsafe-summary result="0"><completed>{done}</completed><errors>{errors}</errors><failures>{failures}</failures><skipped>{skipped}</skipped></failsafe-summary>')


def self_test():
    fq, names = "x.Smoke", ["a", "b", "c"]
    scenarios = [  # (description, fixture kwargs, must pass?)
        ("all tests passed", {}, True),
        ("one skipped test", {"skipped": 1, "mark": "skipped"}, False),
        ("one failed test", {"failures": 1, "mark": "failure"}, False),
        ("one errored test", {"errors": 1, "mark": "error"}, False),
        ("zero tests ran", {"tests": 0, "summary_completed": 0}, False),
        ("a test case is missing from the report", {"tests": 3, "summary_completed": 2}, False),
    ]
    ok = True
    for desc, kw, should_pass in scenarios:
        tmp = tempfile.mkdtemp(prefix="stage3-fs-")
        try:
            names_here = names[:2] if desc.startswith("a test case") else ([] if kw.get("tests") == 0 else names)
            write_fixture(tmp, fq, names_here, **kw)
            problems = check(tmp, fq, names)
            good = (not problems) == should_pass
            print(("OK   " if good else "BAD  ") + desc + ("" if good else f"  problems={problems}"))
            ok = ok and good
        finally:
            shutil.rmtree(tmp, ignore_errors=True)
    tmp = tempfile.mkdtemp(prefix="stage3-fs-")
    good = bool(check(tmp, fq, names))
    print(("OK   " if good else "BAD  ") + "no report file at all")
    shutil.rmtree(tmp, ignore_errors=True)
    print("SELF-TEST " + ("PASSED" if ok and good else "FAILED"))
    return 0 if ok and good else 1


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--reports-dir")
    ap.add_argument("--class", dest="fqcn")
    ap.add_argument("--tests", help="comma separated test method names")
    ap.add_argument("--self-test", action="store_true")
    a = ap.parse_args()
    try:
        if a.self_test:
            return self_test()
        if not (a.reports_dir and a.fqcn and a.tests):
            print("usage: --reports-dir DIR --class FQCN --tests a,b,c")
            return 2
        problems = check(a.reports_dir, a.fqcn, a.tests.split(","))
    except Exception as e:  # noqa: BLE001 - never a silent pass
        print(f"INTERNAL ERROR: {type(e).__name__}: {e}")
        return 2
    for p in problems:
        print("FAIL " + p)
    print("PASS all expected tests executed without failure, error or skip" if not problems else f"FAILED with {len(problems)} problem(s)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
