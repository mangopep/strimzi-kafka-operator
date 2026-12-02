"""TEMPORARY stage-3 smoke helper (never part of the upstream PR): the single parser of the approved image list."""
import re

REPOS = ("quay.io/strimzi/operator", "quay.io/strimzi/kafka")
DIGEST = re.compile(r"^sha256:[0-9a-f]{64}$")


def load(path):
    images = {}
    for line in open(path, encoding="utf-8"):
        if not line.strip() or line.startswith("#"):
            continue
        parts = line.split()
        if len(parts) != 4 or parts[0] in images or not all(DIGEST.match(d) for d in parts[1:]):
            raise ValueError(f"malformed approved image line for {parts[0]}")
        images[parts[0]] = {"index": parts[1], "amd64": parts[2], "config": parts[3]}
    if sorted(images) != sorted(REPOS):
        raise ValueError(f"the approved list must name exactly {REPOS}")
    return images
