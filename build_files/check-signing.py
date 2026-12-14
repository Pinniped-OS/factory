#!/usr/bin/env python3
"""Check the signature policy build_files/signing.sh wrote (factory#199).

Fails unless:
- policy.json's default is "reject", so bootc switch
  --enforce-container-sigpolicy runs (bootc refuses a default of exactly
  insecureAcceptAnything: ostree-ext container/skopeo.rs is_default_insecure);
- docker images under SCOPE need a sigstore signature from PUB, and PUB exists;
- other docker images, and local images, are still accepted;
- registries.d tells containers/image to fetch sigstore attachments for SCOPE.

ROOT, SCOPE and PUB default to the image's own paths, like signing.sh.
"""

import json
import os
from pathlib import Path
import sys

ROOT = os.environ.get("ROOT", "")
SCOPE = os.environ.get("SCOPE", "ghcr.io/pinniped-os")
PUB = os.environ.get("PUB", "/etc/pki/containers/pinniped-os.pub")
ACCEPT = [{"type": "insecureAcceptAnything"}]


def fail(message):
    print(f"check failed: {message}", file=sys.stderr)
    raise SystemExit(1)


def under_root(path):
    # signing.sh's PUB may already include ROOT (CI passes it that way).
    path = path.removeprefix(ROOT)
    return Path(f"{ROOT}{path}")


policy_path = Path(f"{ROOT}/etc/containers/policy.json")
try:
    policy = json.loads(policy_path.read_text())
except (OSError, ValueError) as e:
    fail(f"cannot read {policy_path}: {e}")

if policy.get("default") != [{"type": "reject"}]:
    fail(f"{policy_path} default is {policy.get('default')}, not reject: "
         "bootc switch --enforce-container-sigpolicy would refuse to run")

docker = policy.get("transports", {}).get("docker", {})
rule = docker.get(SCOPE)
if not rule or len(rule) != 1 or rule[0].get("type") != "sigstoreSigned":
    fail(f"{policy_path} has no sigstoreSigned rule for docker {SCOPE}: {rule}")
key = rule[0].get("keyPath", "")
if key != PUB:
    fail(f"{SCOPE} is checked against {key}, not {PUB}")
if not under_root(key).is_file():
    fail(f"{SCOPE} is checked against {key}, which the image does not ship")
if rule[0].get("signedIdentity") != {"type": "matchRepository"}:
    fail(f"{SCOPE} rule must match the repository: {rule[0].get('signedIdentity')}")

for transport in ("docker", "containers-storage", "oci", "oci-archive", "dir", "docker-archive"):
    if policy.get("transports", {}).get(transport, {}).get("") != ACCEPT:
        fail(f"{policy_path} no longer accepts {transport} images outside {SCOPE}")

registries = Path(f"{ROOT}/etc/containers/registries.d/pinniped-os.yaml")
try:
    lines = [line.strip() for line in registries.read_text().splitlines()]
except OSError as e:
    fail(f"cannot read {registries}: {e}")
if lines[:3] != ["docker:", f"{SCOPE}:", "use-sigstore-attachments: true"]:
    fail(f"{registries} does not turn on sigstore attachments for {SCOPE}")

print(f"Signature policy: {SCOPE} needs a signature from {PUB}; default is reject")
