#!/usr/bin/env python3
"""TEMPORARY stage-3 smoke helper (never part of the upstream PR).

Builds the ONLY directory that is uploaded. Files are copied by allowlist; Failsafe XML is reduced to a summary; every output is scanned for
credential-like content. Fail closed: on any finding or error no upload directory is produced and the exit code is not 0.
Maven logs, test log directories and raw Failsafe reports are never copied. Findings name the file and the pattern, never the matched text.
usage: make_bundle.py <stage3-out> <upload-dir>
"""
import fnmatch
import os
import re
import shutil
import sys
import xml.etree.ElementTree as ET

VARIANTS = ("candidate", "baseline")
ALLOW = ["*.txt", "*.md", "clean-state-*.log", "diagnostics/*.txt"] + [
    f"{v}/{p}" for v in VARIANTS for p in ("performance/*.txt", "runtime/*.properties", "runtime/*.yaml", "failure-capture/*/*.txt",
                                           "observer.log", "image-identities.txt", "image-verification.txt", "VARIANT_SUCCESS")]
FORBIDDEN = {
    "PEM block": r"-----BEGIN [A-Z ]+-----",
    "base64 PEM": r"LS0tLS1CRUdJT",
    "kubeconfig credential": r"client-(key|certificate)-data|certificate-authority-data",
    "JSON web token": r"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.",
    "password or token value": r"(?i)(password|passwd|token|api[_-]?key|secret[_-]?key)[\"']?\s*[:=]\s*[\"']?[^\s\"',}]{3,}",
    "JAAS configuration": r"(?i)sasl\.jaas\.config",
    "authorization header": r"(?i)(authorization:|bearer )\s*[A-Za-z0-9._~+/=-]{16,}",
    "access key": r"AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{30,}",
}
MAX_BYTES = 2_000_000


def allowed(rel):
    parts = rel.split("/")
    for pattern in ALLOW:
        want = pattern.split("/")
        if pattern.endswith("performance/*.txt"):
            if parts[:2] == want[:2] and rel.endswith(".txt"):
                return True
        elif len(parts) == len(want) and all(fnmatch.fnmatchcase(p, w) for p, w in zip(parts, want)):
            return True
    return False


def failsafe_summary(path):
    lines = []
    for case in ET.parse(path).getroot().iter("testcase"):
        bad = [c for c in case if c.tag in ("failure", "error", "skipped")]
        detail = "".join(f" {c.tag} type={c.get('type')} message={(c.get('message') or '').splitlines()[0][:200] if c.get('message') else ''}" for c in bad)
        lines.append(f"{case.get('classname')}#{case.get('name')} time={case.get('time')} {'passed' if not bad else ''}{detail}")
    return "\n".join(lines) + "\n"


def scan(text):
    return [name for name, rx in FORBIDDEN.items() if re.search(rx, text)]


def build(src, dst):
    outputs, findings = {}, []
    for root, dirs, files in os.walk(src):
        dirs.sort()
        for name in sorted(files):
            path = os.path.join(root, name)
            rel = os.path.relpath(path, src).replace(os.sep, "/")
            parts = rel.split("/")
            xml = len(parts) == 3 and parts[1] == "failsafe-reports" and fnmatch.fnmatch(parts[2], "TEST-*.xml")
            if not (xml or allowed(rel)):
                continue
            if os.path.islink(path) or os.path.getsize(path) > MAX_BYTES:
                findings.append(f"{rel}: symbolic link or larger than {MAX_BYTES} bytes")
                continue
            if xml:
                rel, text = f"{parts[0]}/failsafe-summary-{parts[2][5:-4]}.txt", failsafe_summary(path)
            else:
                with open(path, encoding="utf-8") as f:
                    text = f.read()
            findings += [f"{rel}: {hit}" for hit in scan(text) + scan(rel)]
            outputs[rel] = text
    if findings or not outputs:
        return findings or ["nothing to upload"]
    for rel, text in outputs.items():
        target = os.path.join(dst, rel)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        with open(target, "w", encoding="utf-8") as f:
            f.write(text)
    print(f"BUNDLE OK: {len(outputs)} files")
    return []


def main():
    if len(sys.argv) != 3 or not os.path.isdir(sys.argv[1]) or os.path.exists(sys.argv[2]):
        print("usage: make_bundle.py <existing stage3-out> <not yet existing upload-dir>")
        return 2
    try:
        findings = build(sys.argv[1], sys.argv[2])
    except Exception as e:  # noqa: BLE001 - fail closed
        findings = [f"internal error {type(e).__name__}"]
        shutil.rmtree(sys.argv[2], ignore_errors=True)
    for f in findings:
        print("BUNDLE REFUSED: " + f)
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())
