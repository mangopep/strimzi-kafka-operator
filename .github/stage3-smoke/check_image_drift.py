#!/usr/bin/env python3
"""TEMPORARY stage-3 smoke check (never part of the upstream PR).

Gate before anything is installed: every approved image must still be retrievable from quay.io BY DIGEST, its content must hash to that digest,
it must contain the recorded linux/amd64 manifest, and that manifest must point at the recorded config. Tags are not consulted: a newer
"latest" does not matter and is never used instead. Anonymous registry access only. Exit codes: 0 = all verified, 1 = failure, 2 = usage.
"""
import argparse
import hashlib
import json
import sys
import urllib.request

import_dir = __file__.rsplit("/", 1)[0]
sys.path.insert(0, import_dir)
import approved  # noqa: E402

ACCEPT = ",".join(["application/vnd.oci.image.index.v1+json", "application/vnd.docker.distribution.manifest.list.v2+json",
                   "application/vnd.oci.image.manifest.v1+json", "application/vnd.docker.distribution.manifest.v2+json"])


def quay_fetch(repo, digest):
    name = repo.split("/", 1)[1]
    with urllib.request.urlopen(f"https://quay.io/v2/auth?service=quay.io&scope=repository:{name}:pull", timeout=30) as r:
        token = json.load(r)["token"]
    req = urllib.request.Request(f"https://quay.io/v2/{name}/manifests/{digest}", headers={"Authorization": "Bearer " + token, "Accept": ACCEPT})
    with urllib.request.urlopen(req, timeout=30) as r:
        return r.read()


def manifest(fetch, repo, digest):
    raw = fetch(repo, digest)
    if "sha256:" + hashlib.sha256(raw).hexdigest() != digest:
        raise ValueError(f"content does not hash to {digest}")
    return json.loads(raw)


def check(images, fetch):
    problems = []
    for repo, want in images.items():
        try:
            index = manifest(fetch, repo, want["index"])
            amd = [m["digest"] for m in index.get("manifests", []) if m.get("platform", {}).get("architecture") == "amd64" and m["platform"].get("os") == "linux"]
            if amd != [want["amd64"]]:
                raise ValueError(f"linux/amd64 manifest is {amd}, expected {want['amd64']}")
            config = manifest(fetch, repo, want["amd64"])["config"]["digest"]
            if config != want["config"]:
                raise ValueError(f"config digest is {config}, expected {want['config']}")
            print(f"OK   {repo}@{want['index']} amd64={want['amd64']} config={want['config']}")
        except Exception as e:  # noqa: BLE001 - any failure to prove availability is a failure
            problems.append(f"{repo}@{want['index']}: {type(e).__name__}: {e}")
    return problems


def self_test():
    def blob(obj):
        raw = json.dumps(obj).encode()
        return "sha256:" + hashlib.sha256(raw).hexdigest(), raw

    config = "sha256:" + "c" * 64
    amd, amd_raw = blob({"config": {"digest": config}})
    index, index_raw = blob({"manifests": [{"digest": amd, "platform": {"architecture": "amd64", "os": "linux"}}]})
    arm, arm_raw = blob({"manifests": [{"digest": amd, "platform": {"architecture": "arm64", "os": "linux"}}]})
    store = {index: index_raw, amd: amd_raw, arm: arm_raw}
    good = {"index": index, "amd64": amd, "config": config}

    def run(want, fetch=lambda r, d: store[d]):
        return bool(check({"quay.io/strimzi/x": want}, fetch))

    results = {
        "approved image passes": not run(good),
        "deleted digest fails": run({**good, "index": "sha256:" + "0" * 64}),
        "tampered content fails": run(good, lambda r, d: store[d] + b" "),
        "missing amd64 fails": run({**good, "index": arm}),
        "different amd64 manifest fails": run({**good, "amd64": "sha256:" + "1" * 64}),
        "different config fails": run({**good, "config": "sha256:" + "2" * 64}),
    }
    for name, ok in results.items():
        print(f"{'ok ' if ok else 'BAD'} {name}")
    print("SELF-TEST " + ("PASSED" if all(results.values()) else "FAILED"))
    return 0 if all(results.values()) else 1


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--expected")
    ap.add_argument("--self-test", action="store_true")
    a = ap.parse_args()
    if a.self_test:
        return self_test()
    if not a.expected:
        print("usage: --expected FILE")
        return 2
    problems = check(approved.load(a.expected), quay_fetch)
    for p in problems:
        print("FAIL " + p)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
