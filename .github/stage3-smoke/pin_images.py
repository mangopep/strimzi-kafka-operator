#!/usr/bin/env python3
"""TEMPORARY stage-3 smoke helper (never part of the upstream PR).

Rewrites the Cluster Operator Deployment of the ephemeral CI checkout (the file the system tests install from) so that every image the test can run
is referenced by approved digest. Strimzi's test code keeps a reference containing "@sha256:" unchanged (StUtils.changeOrgAndTag).
Other moving-tag images (older Kafka versions, build images) get an all-zero digest: using one fails to pull instead of silently pulling "latest".
The rewrite fails unless the expected number of references is found. Running it twice gives the same file.
usage: pin_images.py --expected FILE (--deployment YAML | --print-ref REPOSITORY)
"""
import argparse
import re
import sys

sys.path.insert(0, __file__.rsplit("/", 1)[0])
import approved  # noqa: E402

BLOCKED = "sha256:" + "0" * 64
UNUSED_MOVING = r"quay\.io/strimzi/(kafka:latest-kafka-(?!4\.4\.0\b)[0-9.]+|buildah:latest|maven-builder:latest)"
ALLOWED_OTHER = {"quay.io/strimzi/kafka-bridge:1.2.0"}   # fixed release tag of a component that this test does not deploy


def pin(text, images):
    op = "quay.io/strimzi/operator@" + images["quay.io/strimzi/operator"]["index"]
    kafka = "quay.io/strimzi/kafka@" + images["quay.io/strimzi/kafka"]["index"]
    text = re.sub(r"quay\.io/strimzi/operator:latest(?![\w.-])", op, text)
    text = re.sub(r"quay\.io/strimzi/kafka:latest-kafka-4\.4\.0(?![\w.-])", kafka, text)
    text = re.sub(UNUSED_MOVING, lambda m: "quay.io/strimzi/" + m.group(1).split(":")[0] + "@" + BLOCKED, text)
    found = (text.count(op), text.count(kafka))
    if found != (4, 5):
        raise ValueError(f"expected 4 operator and 5 Kafka references, found {found}: the installation file changed")
    for ref in re.findall(r"quay\.io/strimzi/[\w./-]+(?:[:@][\w.:-]+)?", text):
        if ref not in ({op, kafka} | ALLOWED_OTHER) and not ref.endswith("@" + BLOCKED):
            raise ValueError(f"unpinned image reference left: {ref}")
    return text


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--expected", required=True)
    ap.add_argument("--deployment")
    ap.add_argument("--print-ref")
    a = ap.parse_args()
    try:
        images = approved.load(a.expected)
        if a.print_ref:
            print(f"{a.print_ref}@{images[a.print_ref]['index']}")
        else:
            with open(a.deployment, encoding="utf-8") as f:
                text = pin(f.read(), images)
            with open(a.deployment, "w", encoding="utf-8") as f:
                f.write(text)
            print(f"OK pinned {a.deployment}")
    except Exception as e:  # noqa: BLE001
        print(f"PIN FAILURE: {type(e).__name__}: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
