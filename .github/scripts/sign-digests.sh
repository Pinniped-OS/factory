#!/usr/bin/env bash
# factory#317: sign image digests with cosign, one at a time, retrying when
# the signing services fail. Called by the publish jobs in
# .github/workflows/build.yml and bringup.yml, and by arm32-spike.yml's
# publish steps (factory#324).
#
# The publish job used to run one `cosign sign --recursive` on the index
# after the tags had moved. On 2026-12-11 Rekor failed in the middle of
# that, so monk:45 kept a signed index and arm64 image but an unsigned amd64
# image for 15 hours. bootc and podman check the per-architecture image, so
# amd64 Monk could not be pulled under the shipped policy.
#
# A digest that already verifies is skipped, so a retry or a re-run doesn't
# stack up extra signatures. Each digest must verify before this returns.
#
# Usage: sign-digests.sh <repo@sha256:...>...
#
# Environment:
#   COSIGN_PRIVATE_KEY, COSIGN_PASSWORD   the signing key, as for cosign
#   KEY       the public key to verify with (default: keys/cosign.pub)
#   ATTEMPTS  sign attempts per digest (default: 4)
#   DELAY     seconds before the first retry, doubled each time (default: 30)
set -euo pipefail

key="${KEY:-keys/cosign.pub}"
attempts="${ATTEMPTS:-4}"
delay="${DELAY:-30}"

verified() {
    cosign verify --key "${key}" "$1" > /dev/null 2>&1
}

for ref in "$@"; do
    if [[ "${ref}" != *@sha256:* ]]; then
        echo "::error::${ref} is not a digest reference"
        exit 1
    fi
    if verified "${ref}"; then
        echo "${ref} is already signed"
        continue
    fi
    wait="${delay}"
    for ((attempt = 1; attempt <= attempts; attempt++)); do
        # A failed run may still have pushed the signature, so verify
        # either way before trying again.
        cosign sign --yes --key env://COSIGN_PRIVATE_KEY "${ref}" ||
            echo "::warning::Signing ${ref} failed (attempt ${attempt} of ${attempts})"
        if verified "${ref}"; then
            echo "Signed and verified ${ref}"
            continue 2
        fi
        if ((attempt < attempts)); then
            echo "Retrying in ${wait}s"
            sleep "${wait}"
            wait=$((wait * 2))
        fi
    done
    echo "::error::Could not sign and verify ${ref} after ${attempts} attempts"
    exit 1
done
