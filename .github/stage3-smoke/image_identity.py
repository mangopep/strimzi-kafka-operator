#!/usr/bin/env python3
"""TEMPORARY stage-3 smoke helper (never part of the upstream PR).

extract: reads "kubectl get pods -A -o json" on stdin and prints ONLY namespace, pod, container, image reference and image ID (never env or other fields).
verify : checks the collected lines. Every container (system namespaces aside) must use "repository@approved-index-digest" and report an image ID that is
         the approved index, amd64 manifest or config digest of that repository; all expected components must have been seen. Anything else fails.
"""
import argparse
import json
import sys

sys.path.insert(0, __file__.rsplit("/", 1)[0])
import approved  # noqa: E402

SYSTEM_NAMESPACES = {"kube-system", "local-path-storage"}
REQUIRED = {
    "cluster operator": lambda pod, c: c == "strimzi-cluster-operator",
    "topic operator": lambda pod, c: c == "topic-operator",
    "user operator": lambda pod, c: c == "user-operator",
    "broker": lambda pod, c: c == "kafka" and "-b-" in pod,
    "controller": lambda pod, c: c == "kafka" and "-c-" in pod,
    "scraper": lambda pod, c: "scraper" in pod,
}


def extract(doc):
    for p in doc["items"]:
        ns, pod = p["metadata"]["namespace"], p["metadata"]["name"]
        if ns in SYSTEM_NAMESPACES:
            continue
        status = p.get("status", {})
        ids = {s["name"]: s.get("imageID", "") for s in status.get("containerStatuses", []) + status.get("initContainerStatuses", [])}
        for c in p["spec"].get("initContainers", []) + p["spec"]["containers"]:
            yield f"{ns} {pod} {c['name']} {c['image']} {ids.get(c['name']) or '-'}"


def verify(lines, images):
    problems, seen = [], set()
    for line in sorted(set(lines)):
        parts = line.split()
        if len(parts) != 5:
            problems.append("malformed identity line")
            continue
        ns, pod, container, ref, image_id = parts
        repo = ref.split("@")[0]
        want = images.get(repo)
        if want is None or ref != f"{repo}@{want['index']}":
            problems.append(f"{ns}/{pod}/{container}: image reference {ref} is not approved")
        elif image_id != "-":   # "-" = not started yet; coverage below needs at least one started observation
            if image_id.rsplit("@", 1)[-1] not in want.values():
                problems.append(f"{ns}/{pod}/{container}: image ID {image_id} is not an approved digest of {repo}")
            else:
                seen.update(name for name, match in REQUIRED.items() if match(pod, container))
    problems += [f"never observed running with a verified image: {name}" for name in REQUIRED if name not in seen]
    return problems


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("mode", choices=["extract", "verify"])
    ap.add_argument("--expected")
    ap.add_argument("--identities")
    a = ap.parse_args()
    try:
        if a.mode == "extract":
            print("\n".join(extract(json.load(sys.stdin))))
            return 0
        with open(a.identities, encoding="utf-8") as f:
            problems = verify([x for x in f.read().splitlines() if x.strip()], approved.load(a.expected))
    except Exception as e:  # noqa: BLE001 - never a silent pass
        print(f"IDENTITY FAILURE: {type(e).__name__}")
        return 1
    for p in problems:
        print("IDENTITY FAILURE: " + p)
    if not problems:
        print("IDENTITY OK: every observed container runs an approved image and all expected components were seen")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
