#!/usr/bin/env bash
# Makes the image refuse unsigned Pinniped OS images, once keys/cosign.pub
# is committed. Without the key this does nothing, so unsigned builds keep
# working.
#
# policy.json gets a default of "reject", with every containers/image
# transport accepting anything it isn't told otherwise about, so other
# registries and local images work as before. bootc switch
# --enforce-container-sigpolicy refuses to run while the top-level default
# is insecureAcceptAnything, even with our scoped rule in place (factory#199).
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
# Fedora 45 ships it as /usr/share/containers/policy.json; /etc overrides it.
command -v python3 >/dev/null || dnf5 -y install python3
POLICY="${ROOT}/etc/containers/policy.json" BASE_POLICY="${ROOT}/usr/share/containers/policy.json" \
    SCOPE="${SCOPE}" PUB="${PUB}" python3 - <<'PY'
import json, os

path = os.environ["POLICY"]
policy = {"default": [{"type": "insecureAcceptAnything"}]}
for candidate in (path, os.environ["BASE_POLICY"]):
    try:
        with open(candidate) as f:
            policy = json.load(f)
        break
    except FileNotFoundError:
        continue

ACCEPT = [{"type": "insecureAcceptAnything"}]
# Every transport containers/image registers (alltransports); "atomic" is
# its OpenShift transport. A transport's "" scope applies to everything in
# it that no longer scope matches.
TRANSPORTS = (
    "atomic", "containers-storage", "dir", "docker", "docker-archive",
    "docker-daemon", "oci", "oci-archive", "sif", "tarball",
)
transports = policy.setdefault("transports", {})
if policy.get("default") == ACCEPT:
    for name in TRANSPORTS:
        transports.setdefault(name, {}).setdefault("", ACCEPT)
    policy["default"] = [{"type": "reject"}]

transports.setdefault("docker", {})[os.environ["SCOPE"]] = [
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
