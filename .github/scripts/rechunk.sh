#!/usr/bin/env bash
# factory#36: rechunk an image into content-based layers, check it, and push it
# by digest. Called by the build job in .github/workflows/build-fedora.yml, for
# the images that boot and for the -droidc ones Selkie downloads.
#
# A Containerfile build puts everything it installs into one big layer, so a
# one-package change used to make every installed system download that whole
# layer again. chunkah (github.com/coreos/chunkah) rebuilds the image from its
# final filesystem into content-based layers: one per group of RPMs that
# change together, one per big file, and one for what's left. Timestamps are
# clamped and the layers compressed deterministically, so a layer whose files
# didn't change comes out byte for byte the same, and clients skip it.
# (A spike on two consecutive daily builds: 133 MB of new layers, not 563 MB.)
#
# Usage: rechunk.sh <buildx OCI archive>
#
# Environment:
#   CHUNKAH     the pinned chunkah image, tag@digest. Only the digest is used,
#               since older podman refuses a reference with both.
#   PREVIOUS    the published release tag (ghcr.io/pinniped-os/monk:45), only
#               to report how much of it this build shares. Its manifest for
#               this arch is read, never the image.
#   PLATFORM    linux/amd64, linux/arm64 or linux/arm/v7
#   OVERLAY     optional: droidc for a -droidc image. It has no kernel, so
#               bootc's lint doesn't apply to it.
#   DEST        repository to push to by digest (no tag). A localhost:5000
#               repository starts a throwaway registry, so pull requests run
#               the same push without publishing anything.
#   VM_IMAGE    optional: also write the rechunked image to this OCI archive
#               for the VM boot gate, so it boots exactly what is pushed
#   CHECK_REPEAT optional: rechunk a second time and require identical
#               layers. chunkah keeps no plan from one build to the next,
#               so layers stay the same only because the grouping is a
#               function of the content; this is what tests that.
#   MAX_LAYERS  layer budget (default 100). Docker refuses to run images
#               deeper than 125 layers, and the release notes read the
#               package list with docker run.
#
# Writes digest=<sha256:...> of the pushed manifest to $GITHUB_OUTPUT. That is
# the digest the publish job tags, signs, and attaches the SBOM and provenance
# to, so all of them describe the rechunked image.
set -euo pipefail

src="${1:?usage: rechunk.sh <buildx OCI archive>}"
: "${CHUNKAH:?}" "${PREVIOUS:?}" "${PLATFORM:?}" "${DEST:?}"
max_layers="${MAX_LAYERS:-100}"
vm_image="${VM_IMAGE:-}"
work="${RUNNER_TEMP:-/tmp}/rechunk"
output="${GITHUB_OUTPUT:-/dev/null}"
summary="${GITHUB_STEP_SUMMARY:-/dev/null}"
IFS=/ read -r _ arch variant <<< "${PLATFORM}"
overlay="${OVERLAY:-}"
chunkah="${CHUNKAH/:*@/@}"
# Every file chunkah doesn't know a build time for gets this as its newest
# mtime. Fixed, not the commit's, so those files can't change a layer by
# themselves. chunkah also makes it the image's created time; finish() below
# puts the real one back.
epoch=0

phase_timings=()
log() {
    printf '\n== %s\n' "$*"
    df -h / | tail -n 1
    phase_started=$SECONDS
}

record_timing() {
    local elapsed=$((SECONDS - phase_started))
    printf 'Rechunk timing: %s (%ss)\n' "$1" "${elapsed}"
    phase_timings+=("| $1 | ${elapsed} |")
    phase_started=$SECONDS
}

sudo rm -rf "${work}"
mkdir -p "${work}"
mv "${src}" "${work}/build.tar"

# chunkah reads the image through a read-only image mount, so the build goes
# into root's container storage first. Root, so ownership, file capabilities
# and xattrs are read as the image has them.
log "Loading the build"
sudo skopeo copy --quiet "oci-archive:${work}/build.tar" containers-storage:localhost/rechunk-src:latest
record_timing "OCI archive import into Podman"
rm -f "${work}/build.tar"
# The package list, from whichever package manager the image has.
list_packages='if [ -e /var/lib/dpkg/status ]; then dpkg-query -W; else rpm -qa; fi'
packages_source="$(sudo podman run --rm --network none --security-opt label=disable \
    --entrypoint sh localhost/rechunk-src:latest -c "${list_packages}" | wc -l)"
created="$(sudo podman image inspect --format '{{.Created.UTC.Format "2006-01-02T15:04:05Z"}}' localhost/rechunk-src:latest)"
sudo podman image inspect --format '{{json .Config}}' localhost/rechunk-src:latest | tee "${work}/config.json" > /dev/null
sudo podman pull --quiet "${chunkah}" > /dev/null
# chunkah reads a container's filesystem, never started, so that
# layer_components.py can mark files in it and leave the build alone.
source_container="$(sudo podman create --network none localhost/rechunk-src:latest true)"
source_root="$(sudo podman mount "${source_container}")"
sudo python3 "$(dirname "$0")/layer_components.py" "${source_root}"
record_timing "Source checks and chunkah setup"

# chunkah's --prune /sysroot/ drops the ostree repository the image build
# leaves behind. Its labels name the commit in that repository, which the
# rechunked image doesn't have.
chunk() {
    sudo podman run --rm --security-opt label=disable \
        -v "${source_root}:/chunkah:ro" \
        -v "${work}:/out" \
        "${chunkah}" build \
        --config /out/config.json \
        --arch "${arch}" \
        --prune /sysroot/ \
        --max-layers "${max_layers}" \
        --label ostree.commit- --label ostree.final-diffid- \
        --source-date-epoch "${epoch}" \
        --compressed \
        --output "oci:/out/$1"
    finish "${work}/$1"
}

# Replace what chunkah left in the config: its created time, which Selkie and
# bootc show as the version's date, and the variant of a 32-bit ARM image,
# which droidc picks its image by. The layers stay as they are.
finish() {
    sudo python3 - "$1" "${created}" "${variant}" << 'EOF'
import hashlib
import json
import sys
from pathlib import Path

layout, created, variant = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
index = json.loads((layout / "index.json").read_text())


def replace(descriptor, change):
    old = layout / "blobs/sha256" / descriptor["digest"].removeprefix("sha256:")
    document = json.loads(old.read_text())
    change(document)
    data = json.dumps(document, separators=(",", ":")).encode()
    digest = hashlib.sha256(data).hexdigest()
    old.unlink()
    (layout / "blobs/sha256" / digest).write_bytes(data)
    descriptor.update(digest=f"sha256:{digest}", size=len(data))


def config(document):
    document["created"] = created
    if variant:
        document["variant"] = variant


(manifest,) = index["manifests"]
replace(manifest, lambda document: replace(document["config"], config))
if variant and "platform" in manifest:
    manifest["platform"]["variant"] = variant
(layout / "index.json").write_text(json.dumps(index))
EOF
}

log "Rechunking into at most ${max_layers} layers"
chunk chunked
record_timing "Chunkah"

layer_list() {
    local manifest
    manifest="$(sudo jq -r '.manifests[0].digest' "$1/index.json" | cut -d: -f2)"
    sudo jq -r '.layers[].digest' "$1/blobs/sha256/${manifest}"
}
if [[ -n "${CHECK_REPEAT:-}" ]]; then
    log "Rechunking again"
    chunk again
    if ! diff <(layer_list "${work}/chunked") <(layer_list "${work}/again"); then
        echo "::error::The same input gave different layers"
        exit 1
    fi
    echo "Second run gave identical layers"
    sudo rm -rf "${work}/again"
    record_timing "Chunkah repeatability check"
fi

# The rechunked image is all that's needed from here.
labels_source="$(jq -S '.Labels // {}' "${work}/config.json")"
sudo podman rm --force "${source_container}" > /dev/null
sudo podman rmi --force localhost/rechunk-src:latest "${chunkah}" > /dev/null
sudo chown -R "$(id -u):$(id -g)" "${work}/chunked"
record_timing "Local storage cleanup"

chunked="${work}/chunked"
digest="$(jq -r '.manifests | if length == 1 then .[0].digest else error("expected one manifest") end' "${chunked}/index.json")"
manifest="${chunked}/blobs/sha256/${digest#sha256:}"
config="${chunked}/blobs/sha256/$(jq -r '.config.digest' "${manifest}" | cut -d: -f2)"

# The shape: more than a handful of layers (one means chunkah found no
# packages), within the budget.
log "Checking ${digest}"
layers="$(jq '.layers | length' "${manifest}")"
if ((layers < 10 || layers > max_layers)); then
    echo "::error::${layers} layers, expected 10 to ${max_layers}"
    exit 1
fi

# What the build set must survive: the labels (bar the two that name the
# ostree commit chunkah dropped), and what a bootc image needs to be one.
labels_new="$(jq -S '.config.Labels // {}' "${config}")"
expected="$(jq -S 'del(.["ostree.commit"], .["ostree.final-diffid"])' <<< "${labels_source}")"
if [[ "${labels_new}" != "${expected}" ]]; then
    echo "::error::The labels changed in the rechunk"
    diff <(echo "${expected}") <(echo "${labels_new}") || true
    exit 1
fi
if ! jq -e '.["containers.bootc"] == "1"' <<< "${labels_new}" > /dev/null; then
    echo "::error::The rechunked image lost its containers.bootc label"
    exit 1
fi
if [[ "$(jq -c '.config.Cmd' "${config}")" != "$(jq -c '.Cmd' "${work}/config.json")" ]]; then
    echo "::error::The rechunked image's Cmd changed"
    exit 1
fi

# The image itself, under docker as the release notes read it: it must
# load (docker's layer limit), list every package and, unless it's a -droidc
# image, pass bootc's lint.
skopeo copy --quiet "oci:${chunked}" docker-daemon:localhost/rechunked:latest
record_timing "Manifest checks and Docker import"
if [[ "${overlay}" != droidc ]]; then
    docker run --rm localhost/rechunked:latest bootc container lint
fi
packages="$(docker run --rm --network none --entrypoint sh localhost/rechunked:latest -c "${list_packages}" | wc -l)"
docker rmi localhost/rechunked:latest > /dev/null
if [[ "${packages}" != "${packages_source}" || "${packages}" -lt 100 ]]; then
    echo "::error::${packages} packages in the rechunked image, ${packages_source} in the build"
    exit 1
fi
echo "${layers} layers, ${packages} packages"
record_timing "Docker bootc and package checks"

# What a client updating from the published image would download. The first
# rechunked build shares little with today's buildx images, so this only
# means something from the second one on. It's only a report: the registry can
# list a manifest and then say it doesn't have it, and that must not fail a
# build that is itself fine.
previous=""
reused=0
reused_bytes=0
if index="$(skopeo inspect --no-creds --raw "docker://${PREVIOUS}" 2> /dev/null)"; then
    if jq -e '.manifests' <<< "${index}" > /dev/null; then
        pdigest="$(jq -r --arg a "${arch}" \
            '[.manifests[] | select(.platform.architecture == $a) | .digest][0] // empty' <<< "${index}")"
    else
        pdigest="sha256:$(printf '%s' "${index}" | sha256sum | cut -d' ' -f1)"
    fi
    if [[ -z "${pdigest}" ]]; then
        echo "${PREVIOUS} has no ${arch} image yet"
    elif previous_manifest="$(skopeo inspect --no-creds --raw "docker://${PREVIOUS%:*}@${pdigest}")" &&
        jq -e '.layers' <<< "${previous_manifest}" > /dev/null; then
        previous="${PREVIOUS%:*}@${pdigest}"
        read -r reused reused_bytes < <(jq -r --argjson prev "${previous_manifest}" '
            [$prev.layers[].digest] as $old
            | [.layers[] | select(.digest | IN($old[]))]
            | "\(length) \(map(.size) | add // 0)"' "${manifest}")
    else
        echo "::warning::Couldn't read ${PREVIOUS%:*}@${pdigest}, so there's no report of what an update downloads"
    fi
fi
{
    echo "### Rechunked ${DEST##*/} (${arch})"
    echo
    jq -r --arg reused "${reused}" --arg reused_bytes "${reused_bytes}" --arg previous "${previous}" '
        def gb: . / 1e9 * 100 | round / 100 | tostring + " GB";
        (.layers | map(.size) | add) as $total
        | "- \(.layers | length) layers, \($total | gb) compressed, largest \(.layers | map(.size) | max | gb)",
          if $previous == "" then "- No published image could be read to compare with"
          else "- Same as \($previous): \($reused) layers, \($reused_bytes | tonumber | gb); an update downloads \(($total - ($reused_bytes | tonumber)) | gb)" end
    ' "${manifest}"
    echo
} | tee -a "${summary}"

if [[ -n "${vm_image}" ]]; then
    log "Writing ${vm_image} for the VM boot gate"
    skopeo copy --quiet "oci:${chunked}" "oci-archive:${vm_image}"
    record_timing "VM archive export"
fi

# Push by digest. A digest in the destination makes skopeo keep the manifest
# exactly as rechunked (containers/image copy/single.go), so this digest is
# the one the registry serves.
tls=()
if [[ "${DEST}" == localhost:5000/* ]]; then
    tls=(--dest-tls-verify=false)
    if ! curl -fsS http://localhost:5000/v2/ > /dev/null 2>&1; then
        docker run -d --name rechunk-registry -p 5000:5000 registry:2 > /dev/null
        sleep 2
    fi
fi
log "Pushing ${DEST}@${digest}"
skopeo copy --quiet --retry-times 3 "${tls[@]}" "oci:${chunked}" "docker://${DEST}@${digest}"
served="sha256:$(skopeo inspect "${tls[@]/dest-/}" --raw "docker://${DEST}@${digest}" | sha256sum | cut -d' ' -f1)"
if [[ "${served}" != "${digest}" ]]; then
    echo "::error::The registry serves ${served} for ${DEST}@${digest}"
    exit 1
fi
record_timing "Registry push and digest verification"
{
    printf '\n| Rechunk phase | Seconds |\n| --- | ---: |\n'
    printf '%s\n' "${phase_timings[@]}"
} >> "${summary}"
rm -rf "${chunked}"
echo "digest=${digest}" >> "${output}"
echo "Pushed ${DEST}@${digest}"
