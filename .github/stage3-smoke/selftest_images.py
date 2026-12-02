#!/usr/bin/env python3
"""TEMPORARY stage-3 smoke negative controls for image pinning, identity verification and the upload bundle (never part of the upstream PR)."""
import os
import sys
import tempfile

here = sys.argv[1]
sys.path.insert(0, here)
import approved  # noqa: E402
import image_identity  # noqa: E402
import make_bundle  # noqa: E402
import pin_images  # noqa: E402

bad = []


def check(name, ok):
    print(f"{'ok ' if ok else 'BAD'} {name}")
    if not ok:
        bad.append(name)


def raises(fn):
    try:
        fn()
    except ValueError:
        return True
    return False


images = approved.load(os.path.join(here, "expected-images.txt"))
op, kafka = images["quay.io/strimzi/operator"], images["quay.io/strimzi/kafka"]
yaml = open(os.path.join(here, "../../packaging/install/cluster-operator/060-Deployment-strimzi-cluster-operator.yaml"), encoding="utf-8").read()
pinned = pin_images.pin(yaml, images)
check("pin: the real installation file pins cleanly", pinned.count(op["index"]) == 4 and pinned.count(kafka["index"]) == 5)
check("pin: no moving tag is left", ":latest" not in pinned)
check("pin: running twice changes nothing", pin_images.pin(pinned, images) == pinned)
check("pin: a missing reference fails", raises(lambda: pin_images.pin(yaml.replace("quay.io/strimzi/operator:latest", "x", 1), images)))
check("pin: an unknown moving image fails", raises(lambda: pin_images.pin(yaml + "\nimage: quay.io/strimzi/other:latest\n", images)))

O, K = "quay.io/strimzi/operator@" + op["index"], "quay.io/strimzi/kafka@" + kafka["index"]
good = [f"co-namespace co strimzi-cluster-operator {O} {O}", f"co-namespace eo topic-operator {O} {op['config']}",
        f"co-namespace eo user-operator {O} quay.io/strimzi/operator@{op['amd64']}", f"co-namespace c-b-0 kafka {K} {K}",
        f"co-namespace c-c-1 kafka {K} {K}", f"co-namespace c-scraper x {K} {K}"]
v = lambda lines: image_identity.verify(lines, images)  # noqa: E731
check("identity: approved set passes", not v(good))
check("identity: moving tag fails", v(good + ["co-namespace p x quay.io/strimzi/kafka:latest-kafka-4.4.0 -"]))
check("identity: unapproved image (test clients) fails", v(good + ["co-namespace p x quay.io/strimzi-test-clients/test-clients:latest -"]))
check("identity: other image ID fails", v(good + [f"co-namespace p x {K} sha256:{'9' * 64}"]))
check("identity: operator digest under the Kafka name fails", v(good + [f"co-namespace p x {K} {op['config']}"]))
check("identity: a component never seen fails", v(good[:-1]))
check("identity: only not-started containers fails", v([line.rsplit(" ", 1)[0] + " -" for line in good]))
check("identity: nothing collected fails", v([]))
doc = {"items": [{"metadata": {"namespace": "n", "name": "p"}, "spec": {"containers": [{"name": "c", "image": K, "env": [{"name": "A", "value": "hunter2"}]}]}, "status": {}}]}
check("identity: extraction keeps no environment values", list(image_identity.extract(doc)) == [f"n p c {K} -"])


def bundle(files):
    root = tempfile.mkdtemp()
    for rel, text in files.items():
        path = os.path.join(root, "src", rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)
    dst = os.path.join(root, "upload")
    findings = make_bundle.build(os.path.join(root, "src"), dst)
    out = sorted(os.path.relpath(os.path.join(r, n), dst) for r, _, ns in os.walk(dst) for n in ns)
    return findings, out


xml = '<testsuite><testcase classname="A" name="t" time="1"><error type="T" message="boom">stack hunter2</error></testcase><system-out>password=hunter2</system-out></testsuite>'
findings, out = bundle({"evidence.md": "fine\n", "candidate/maven.log": "password=hunter2", "candidate/systemtest-logs/a.log": "x",
                        "candidate/failsafe-reports/TEST-A.xml": xml, "candidate/failsafe-reports/A.txt": "raw", "diagnostics/pods.txt": "ok"})
check("bundle: only allowlisted files, raw XML reduced to a summary", not findings and out == ["candidate/failsafe-summary-A.txt", "diagnostics/pods.txt", "evidence.md"])
for label, secret in [("private key", "-----BEGIN PRIVATE KEY-----"), ("password", "password: hunter2"), ("kubeconfig", "client-key-data: abc"),
                      ("token", "token=abcdef123456"), ("base64 certificate", "LS0tLS1CRUdJTiBDRVJU"), ("bearer", "Authorization: Bearer abcdefghijklmnopqrstu")]:
    findings, out = bundle({"evidence.md": "fine\n", "candidate/observer.log": secret})
    check(f"bundle: {label} refuses the whole upload without echoing it", bool(findings) and not out and "hunter2" not in str(findings))
check("bundle: nothing to upload is a failure", bool(bundle({"candidate/maven.log": "x"})[0]))

print(f"image controls: {len(bad)} unexpected")
sys.exit(1 if bad else 0)
