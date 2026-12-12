#!/usr/bin/env bash
# Compare archive and directory handoffs for one image on a disposable native runner.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

image="${1:?usage: benchmark.sh <monk|ringed>}"
arch="$(uname -m)"
case "${image}:${arch}" in
    monk:x86_64|ringed:aarch64) order=(archive layout) ;;
    ringed:x86_64|monk:aarch64) order=(layout archive) ;;
    *) echo "Choose Monk or Ringed on an x86_64 or aarch64 runner" >&2; exit 2 ;;
esac

matrix="$(python3 .github/scripts/matrix.py | sed -n 's/^build=//p')"
row="$(jq -ce --arg image "${image}" --arg arch "${arch}" \
    '.include[] | select(.id == $image and .arch == $arch)' <<< "${matrix}")"
platform="$(jq -er '.platform' <<< "${row}")"
version="$(jq -er '.tag' <<< "${row}").$(date -u +%Y%m%d)"
revision="$(git rev-parse HEAD)"
CHUNKAH="${CHUNKAH:-quay.io/coreos/chunkah:v0.7.1@sha256:71e593421c5de7dcc7c8c5c50e98d3bac572055a76f399f61a491d123c20a523}"
PREVIOUS="$(jq -er '"\(.registry)/\(.image):\(.tag)"' <<< "${row}")"
PLATFORM="${platform}"
export CHUNKAH PREVIOUS PLATFORM
summary="${GITHUB_STEP_SUMMARY:-/dev/null}"

# The production script owns these names for the duration of a rechunk.
if docker container inspect rechunk-registry > /dev/null 2>&1 ||
   docker image inspect localhost/rechunked:latest > /dev/null 2>&1 ||
   sudo podman image exists localhost/rechunk-src:latest; then
    echo "Use a disposable runner without existing rechunk state" >&2
    exit 1
fi

scratch="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/factory-rechunk-ab.XXXXXX")"
builder="${scratch##*/}"
registry_started=false
cleanup() {
    if [[ "${registry_started}" == true ]]; then
        docker rm -f rechunk-registry > /dev/null 2>&1 || true
    fi
    docker buildx rm "${builder}" > /dev/null 2>&1 || true
    sudo rm -rf -- "${scratch}"
}
trap cleanup EXIT

docker buildx version
docker buildx create --name "${builder}" --driver docker-container > /dev/null
docker buildx inspect "${builder}" --bootstrap
docker pull registry:2 > /dev/null

args="$(jq -er --arg version "${version}" '
    "BASE_IMAGE=\(.base_image)",
    "RELEASE=\(.release)",
    "BASE_DIGEST=\(.base_digest)",
    "IMAGE_BASE=\(.base)",
    "IMAGE_NAME=\(.image)",
    "IMAGE_PLATFORM=\(.overlay)",
    "IMAGE_PRETTY_NAME=\(.pretty_name)",
    "IMAGE_REF=\(.registry)/\(.image)",
    "IMAGE_VERSION=\($version)",
    "DROIDC_SESSION_COMPAT=\(.session_compat)"' <<< "${row}")"
labels="$(jq -er --arg version "${version}" --arg revision "${revision}" \
    --arg repo "${GITHUB_REPOSITORY:-Pinniped-OS/factory}" '
    "org.opencontainers.image.title=Pinniped OS \(.pretty_name)",
    "org.opencontainers.image.description=\(.description)",
    "org.opencontainers.image.source=https://github.com/\($repo)",
    "org.opencontainers.image.revision=\($revision)",
    "org.opencontainers.image.version=\($version)",
    "org.opencontainers.image.licenses=MIT",
    "org.opencontainers.image.vendor=Pinniped OS",
    "io.github.pinniped-os.base=\(.base)"' <<< "${row}")"
build=(docker buildx build --builder "${builder}" --progress plain --file Containerfile --target bootc
    --platform "${platform}" --provenance=false --sbom=false --build-arg SOURCE_DATE_EPOCH=0)
while IFS= read -r arg; do
    build+=(--build-arg "${arg}")
done <<< "${args}"
while IFS= read -r label; do
    build+=(--label "${label}")
done <<< "${labels}"

# Warm the shared solve and compressed layer blobs before timing either exporter.
"${build[@]}" --metadata-file "${scratch}/warm.json" --output "type=oci,dest=${scratch}/warm.tar" .
rm -f "${scratch}/warm.tar"
built_digest="$(jq -er '."containerimage.digest"' "${scratch}/warm.json")"

declare -A paths=( [archive]="${scratch}/build.tar" [layout]="${scratch}/build.oci" )
declare -A tar_modes=( [archive]=true [layout]=false )
declare -A export_seconds rechunk_seconds vm_digests archive_hashes
for format in "${order[@]}"; do
    printf '\n== Exporting cached %s as OCI %s\n' "${image}" "${format}"
    started=$SECONDS
    "${build[@]}" --metadata-file "${scratch}/${format}.json" \
        --output "type=oci,tar=${tar_modes[${format}]},dest=${paths[${format}]}" .
    export_seconds[${format}]=$((SECONDS - started))
    actual="$(jq -er '."containerimage.digest"' "${scratch}/${format}.json")"
    if [[ "${actual}" != "${built_digest}" ]]; then
        echo "Exported ${format} digest ${actual} differs from warmed image ${built_digest}" >&2
        exit 1
    fi
done
docker buildx rm "${builder}" > /dev/null

for format in "${order[@]}"; do
    work="${scratch}/${format}"
    mkdir "${work}"
    vm_archive=
    repeat=
    if [[ "${image}:${arch}" == monk:x86_64 ]]; then
        vm_archive="${work}/vm-image.tar"
        repeat=1
    fi
    printf '\n== Rechunking from OCI %s\n' "${format}"
    started=$SECONDS
    registry_started=true
    RUNNER_TEMP="${work}" GITHUB_OUTPUT="${work}/digest" DEST="localhost:5000/${image}-${format}" \
        VM_IMAGE="${vm_archive}" CHECK_REPEAT="${repeat}" .github/scripts/rechunk.sh "${paths[${format}]}"
    rechunk_seconds[${format}]=$((SECONDS - started))
    docker rm -f rechunk-registry > /dev/null
    registry_started=false
    if [[ -n "${vm_archive}" ]]; then
        archive_hash="$(sha256sum "${vm_archive}" | cut -d' ' -f1)"
        archive_hashes[${format}]="${archive_hash}"
        raw_hash="$(skopeo inspect --raw "oci-archive:${vm_archive}" | sha256sum | cut -d' ' -f1)"
        vm_digests[${format}]="sha256:${raw_hash}"
        rm -f "${vm_archive}"
    fi
done

{
    printf '\n### OCI handoff on %s (%s)\n\n' "${image}" "${arch}"
    printf 'Cold build excluded. Export and rechunk order: %s then %s.\n\n' "${order[@]}"
    printf '| Measurement | Archive (s) | Layout (s) |\n| --- | ---: | ---: |\n'
    printf '| Warm Buildx export | %s | %s |\n' "${export_seconds[archive]}" "${export_seconds[layout]}"
    printf '| Rechunk, validate, and push locally | %s | %s |\n\n' \
        "${rechunk_seconds[archive]}" "${rechunk_seconds[layout]}"
    printf 'Buildx image digest: `%s`\n\n' "${built_digest}"
    printf 'Rechunked archive image: `%s`\n\n' "$(cat "${scratch}/archive/digest")"
    printf 'Rechunked layout image: `%s`\n' "$(cat "${scratch}/layout/digest")"
    if [[ -n "${vm_digests[archive]:-}" ]]; then
        printf '\nVM archive image digests: `%s` and `%s`\n' "${vm_digests[archive]}" "${vm_digests[layout]}"
        printf '\nVM tar SHA-256 values: `%s` and `%s`\n' "${archive_hashes[archive]}" "${archive_hashes[layout]}"
    fi
} | tee -a "${summary}"
diff -u "${scratch}/archive/digest" "${scratch}/layout/digest"
if [[ -n "${vm_digests[archive]:-}" ]]; then
    digest="$(sed -n 's/^digest=//p' "${scratch}/archive/digest")"
    if [[ "${vm_digests[archive]}" != "${digest}" || "${vm_digests[layout]}" != "${digest}" ]]; then
        echo "The VM archives must both carry the exact rechunked image" >&2
        exit 1
    fi
fi
