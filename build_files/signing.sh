#!/usr/bin/env bash
# Makes the image refuse unsigned Pinniped OS images, once keys/cosign.pub
# is committed. Without the key this does nothing, so unsigned builds keep
# working.
#
# ROOT, SCOPE and PUB let CI test this against a scratch directory and a
# local registry.
set -euo pipefail

ROOT="${ROOT:-}"
KEY="${CTX:-/ctx}/keys/cosign.pub"
SCOPE="${SCOPE:-ghcr.io/pinniped-os}"
PUB="${PUB:-/etc/pki/containers/pinniped-os.pub}"

if [[ ! -f "${KEY}" ]]; then
    echo "No keys/cosign.pub yet: images stay unsigned and signatures are not checked."
    exit 0
fi

install -D -m 0644 "${KEY}" "${ROOT}${PUB#"${ROOT}"}"

# Fetch cosign signatures as OCI attachments next to the image.
install -d -m 0755 "${ROOT}/etc/containers/registries.d"
cat > "${ROOT}/etc/containers/registries.d/pinniped-os.yaml" <<YAML
docker:
  ${SCOPE}:
    use-sigstore-attachments: true
YAML

# Add our scope to the distribution's policy.json, keeping its other rules.
command -v python3 >/dev/null || dnf5 -y install python3
POLICY="${ROOT}/etc/containers/policy.json" SCOPE="${SCOPE}" PUB="${PUB}" python3 - <<'PY'
import json, os

path = os.environ["POLICY"]
try:
    with open(path) as f:
        policy = json.load(f)
except FileNotFoundError:
    policy = {"default": [{"type": "insecureAcceptAnything"}]}

policy.setdefault("transports", {}).setdefault("docker", {})[os.environ["SCOPE"]] = [
    {
        "type": "sigstoreSigned",
        "keyPath": os.environ["PUB"],
        "signedIdentity": {"type": "matchRepository"},
    }
]

with open(path, "w") as f:
    json.dump(policy, f, indent=4)
    f.write("\n")
print(f"policy.json: {os.environ['SCOPE']} now needs a signature from {os.environ['PUB']}")
PY
