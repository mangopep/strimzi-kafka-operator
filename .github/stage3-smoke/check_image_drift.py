#!/usr/bin/env python3
"""TEMPORARY stage-3 smoke check (never part of the upstream PR).

The published images are referenced by moving tags (latest). This gate compares the digests that quay.io currently serves with the digests
recorded when the test was prepared, and fails on any difference, so the evidence always names the exact images that were tested.
Only the public quay.io API is read, without credentials. Exit codes: 0 = identical, 1 = drift or lookup failure, 2 = usage error.
"""
import argparse
import json
import sys
import urllib.request


def current_digest(repo, tag):
    url = f"https://quay.io/api/v1/repository/{repo}/tag/?specificTag={tag}&limit=1"
    with urllib.request.urlopen(url, timeout=30) as r:
        tags = json.load(r).get("tags", [])
    return tags[0]["manifest_digest"] if tags else None


def check(expected_lines, lookup):
    problems = []
    for line in expected_lines:
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        ref, digest = line.split()
        repo, tag = ref.split(":", 1)
        try:
            got = lookup(repo, tag)
        except Exception as e:  # noqa: BLE001 - a failed lookup is a failure, not a pass
            problems.append(f"{ref}: lookup failed ({e})")
            continue
        if got != digest:
            problems.append(f"{ref}: expected {digest} but quay.io serves {got}")
        else:
            print(f"OK   {ref} {digest}")
    return problems


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--expected")
    ap.add_argument("--self-test", action="store_true")
    a = ap.parse_args()
    if a.self_test:
        lines = ["strimzi/operator:latest sha256:aaa", "strimzi/kafka:latest-kafka-4.4.0 sha256:bbb"]
        same = not check(lines, lambda r, t: {"strimzi/operator": "sha256:aaa", "strimzi/kafka": "sha256:bbb"}[r])
        drift = bool(check(lines, lambda r, t: "sha256:aaa" if r == "strimzi/operator" else "sha256:CHANGED"))
        broken = bool(check(lines, lambda r, t: (_ for _ in ()).throw(OSError("network down"))))
        ok = same and drift and broken
        print(f"identical passes={same}, drift detected={drift}, lookup failure detected={broken}")
        print("SELF-TEST " + ("PASSED" if ok else "FAILED"))
        return 0 if ok else 1
    if not a.expected:
        print("usage: --expected FILE")
        return 2
    problems = check(open(a.expected).read().splitlines(), current_digest)
    for p in problems:
        print("FAIL " + p)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
