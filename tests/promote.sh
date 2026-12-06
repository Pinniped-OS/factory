#!/usr/bin/env bash
# factory#31: promotion and rollback end to end against a local registry,
# with the same promote.py both workflows run. Small FROM scratch indexes
# stand in for hooded:45-sdm845 (aarch64 only) and generic hooded:45
# (x86_64 and aarch64), each labelled the way build.yml labels images and
# signed recursively with a throwaway key, as the publish job signs.
#
# Checks that promotion points the stable tags at the tested index digest
# itself, that cosign and a bootc-style signature policy (build_files/signing.sh)
# still accept the promoted tag, that a rollback to an earlier dated tag or
# digest does the same, and that promote.py refuses a hold it can't read, an
# unheld rollback, an unsigned index and a digest from another stream.
#
# Needs podman, skopeo, cosign, python3 and jq, and a registry:2 at
# REGISTRY (default localhost:5000) without TLS. Run from the repository
# root: bash tests/promote.sh
set -euo pipefail

REGISTRY="${REGISTRY:-localhost:5000}"
SCOPE="${REGISTRY}/test"
REPO="${SCOPE}/hooded"
export COSIGN_PASSWORD=""
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

step() { printf '\n== %s\n' "$*"; }
fail() { echo "::error::$*"; exit 1; }
digest_of() { echo "sha256:$(skopeo inspect --raw --tls-verify=false "docker://${REPO}:$1" | sha256sum | cut -d' ' -f1)"; }
promote() {
    python3 .github/scripts/promote.py run --registry "${SCOPE}" --insecure-registry \
        --key "${work}/keys/cosign.pub" --summary "${work}/summary.md" "$@"
}
refused() {
    if promote "$@" > "${work}/refused.log" 2>&1; then
        cat "${work}/refused.log"
        fail "promote.py $* was not refused"
    fi
    grep '::error::' "${work}/refused.log"
}

# push VERSION PLATFORMS TAG...: build a FROM scratch index labelled VERSION
# for PLATFORMS and push it under each TAG. Prints the index digest.
push() {
    local version="$1" platforms="$2" name="localhost/promote-test:${1}"
    shift 2
    mkdir -p "${work}/ctx"
    echo "${version}" > "${work}/ctx/version"
    printf 'FROM scratch\nCOPY version /version\nLABEL org.opencontainers.image.version=%s\n' "${version}" \
        > "${work}/ctx/Containerfile"
    podman manifest rm "${name}" > /dev/null 2>&1 || true
    # One build per platform, each with its own content and no cache: the
    # runner's podman (4.9) otherwise reuses the first platform's image for
    # the second, and the index ends up with one architecture.
    local platform
    for platform in ${platforms//,/ }; do
        echo "${version} ${platform}" > "${work}/ctx/version"
        podman build -q --no-cache --platform "${platform}" --manifest "${name}" "${work}/ctx" > /dev/null
    done
    local first="$1"
    podman manifest push --all --tls-verify=false "${name}" "docker://${REPO}:${first}" > /dev/null
    shift
    for tag in "$@"; do
        skopeo copy -q --all --preserve-digests --insecure-policy \
            --src-tls-verify=false --dest-tls-verify=false \
            "docker://${REPO}:${first}" "docker://${REPO}:${tag}"
    done
    digest_of "${first}"
}

sign() {
    cosign sign --yes --recursive --tlog-upload=false --allow-insecure-registry \
        --key "${work}/keys/cosign.key" "${REPO}@$1" > /dev/null 2>&1
}

# The policy bootc enforces on a device (build_files/signing.sh), scoped to
# the test registry, and a pull under it.
policy_pull() {
    skopeo copy -q --src-tls-verify=false --override-arch arm64 --override-os linux \
        --policy "${work}/root/etc/containers/policy.json" \
        --registries.d "${work}/root/etc/containers/registries.d" \
        "docker://${REPO}:$1" "dir:${work}/pulled-$2"
}

step "Throwaway key and device policy"
mkdir -p "${work}/keys" "${work}/root/etc/containers"
(cd "${work}/keys" && cosign generate-key-pair > /dev/null 2>&1)
echo '{"default":[{"type":"insecureAcceptAnything"}]}' > "${work}/root/etc/containers/policy.json"
CTX="${work}" ROOT="${work}/root" SCOPE="${SCOPE}" \
    PUB="${work}/root/etc/pki/containers/pinniped-os.pub" bash build_files/signing.sh

step "Yesterday's promoted build, today's build on testing, a generic hooded:45 build"
old="$(push 45-sdm845.20261201 linux/arm64 45-sdm845-20261201 45-sdm845 fedora-sdm845)"
sign "${old}"
new="$(push 45-sdm845.20261205 linux/arm64 45-sdm845-testing 45-sdm845-20261205)"
sign "${new}"
generic="$(push 45.20261205 linux/amd64,linux/arm64 45-testing 45-20261205)"
sign "${generic}"
echo "old ${old}"
echo "new ${new}"
echo "generic ${generic}"
[[ "$(digest_of 45-sdm845)" == "${old}" ]] || fail "setup: stable isn't the old build"

step "A typo in PROMOTE_HOLD stops promotion"
refused --target hooded:45-sdm845 --source 45-sdm845-testing --expect "${new}" --if-not-held \
    --hold "hooded:45-sdm84"
[[ "$(digest_of 45-sdm845)" == "${old}" ]] || fail "a bad hold moved stable"

step "A held tag stays put"
promote --target hooded:45-sdm845 --source 45-sdm845-testing --expect "${new}" --if-not-held \
    --hold "hooded:45-sdm845"
[[ "$(digest_of 45-sdm845)" == "${old}" ]] || fail "a held tag moved"

step "Automatic promotion, as the promote job runs it"
promote --target hooded:45-sdm845 --source 45-sdm845-testing --expect "${new}" --if-not-held --hold ""
for tag in 45-sdm845 fedora-sdm845 45-sdm845-testing; do
    got="$(digest_of "${tag}")"
    [[ "${got}" == "${new}" ]] || fail "${tag} is ${got}, not the tested index ${new}"
    echo "${REPO}:${tag} = ${got}"
done
cosign verify --key "${work}/keys/cosign.pub" --allow-insecure-registry --insecure-ignore-tlog=true \
    "${REPO}:45-sdm845" > /dev/null 2>&1 || fail "cosign rejects the promoted tag"
echo "cosign verify ${REPO}:45-sdm845: ok"
policy_pull 45-sdm845 promoted || fail "the device policy rejects the promoted tag"
echo "Device policy accepts ${REPO}:45-sdm845"

step "The device policy really checks: an unsigned tag is rejected"
unsigned="$(push 45-sdm845.20261206 linux/arm64 45-sdm845-20261206)"
if policy_pull 45-sdm845-20261206 unsigned 2> /dev/null; then
    fail "the device policy accepted an unsigned image"
fi
echo "Device policy rejects ${REPO}:45-sdm845-20261206 (unsigned)"

step "A multi-arch index promotes whole, even with no stable tag yet"
promote --target hooded:45 --source 45-testing --expect "${generic}" --if-not-held --hold "hooded:45-sdm845"
for tag in 45 fedora; do
    [[ "$(digest_of "${tag}")" == "${generic}" ]] || fail "hooded:${tag} isn't the tested index"
done
[[ "$(digest_of 45-sdm845)" == "${new}" ]] || fail "promoting hooded:45 touched hooded:45-sdm845"
skopeo inspect --raw --tls-verify=false "docker://${REPO}:45" \
    | jq -e '[.manifests[].platform.architecture] | sort == ["amd64", "arm64"]' > /dev/null \
    || fail "hooded:45 lost an architecture"
echo "${REPO}:45 and :fedora = ${generic}, both architectures"

step "A digest from another stream never reaches the phone's tag"
refused --target hooded:45-sdm845 --source "${generic}" --rollback --confirm hooded:45-sdm845 --hold all
[[ "$(digest_of 45-sdm845)" == "${new}" ]] || fail "a generic build moved the phone's tag"

step "An unsigned index is refused"
refused --target hooded:45-sdm845 --source 45-sdm845-20261206 --rollback --confirm hooded:45-sdm845 --hold all
[[ "$(digest_of 45-sdm845)" == "${new}" ]] || fail "an unsigned build moved stable"

step "A rollback without a hold is refused"
refused --target hooded:45-sdm845 --source 45-sdm845-20261201 --rollback --confirm hooded:45-sdm845 --hold ""

step "Rollback to yesterday's dated tag, as promote.yml runs it"
promote --target hooded:45-sdm845 --source 45-sdm845-20261201 --rollback --confirm hooded:45-sdm845 \
    --hold "hooded:45-sdm845"
for tag in 45-sdm845 fedora-sdm845; do
    [[ "$(digest_of "${tag}")" == "${old}" ]] || fail "${tag} didn't roll back to ${old}"
done
[[ "$(digest_of 45-sdm845-testing)" == "${new}" ]] || fail "a rollback moved testing"
cosign verify --key "${work}/keys/cosign.pub" --allow-insecure-registry --insecure-ignore-tlog=true \
    "${REPO}:45-sdm845" > /dev/null 2>&1 || fail "cosign rejects the rolled-back tag"
policy_pull 45-sdm845 rolled-back || fail "the device policy rejects the rolled-back tag"
echo "${REPO}:45-sdm845 = ${old}, cosign and the device policy accept it"

step "Roll forward again by digest"
promote --target hooded:45-sdm845 --source "${new}" --rollback --confirm hooded:45-sdm845 --hold all
[[ "$(digest_of 45-sdm845)" == "${new}" ]] || fail "rolling forward by digest failed"

step "Summary"
cat "${work}/summary.md"
echo "Promotion and rollback work; refusals hold (unsigned ${unsigned})"
