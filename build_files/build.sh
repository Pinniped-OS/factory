#!/usr/bin/env bash
# Entry point for every image build. Runs inside the Containerfile's
# build stage with the repo's build_files and system_files mounted at /ctx.
set -euo pipefail

: "${IMAGE_NAME:?IMAGE_NAME must be set, for example monk or harbor}"
: "${RELEASE:?RELEASE must be set, for example 45}"

CTX=/ctx
export CTX

if [[ ! -d "${CTX}/build_files/${IMAGE_NAME}" ]]; then
    echo "No build_files/${IMAGE_NAME}/ directory: unknown image '${IMAGE_NAME}'" >&2
    exit 1
fi

run_dir() {
    local dir="$1" script
    shopt -s nullglob
    for script in "${dir}"/*.sh; do
        echo "::group:: ${script#"${CTX}"/}"
        bash "${script}"
        echo "::endgroup::"
    done
    shopt -u nullglob
}

copy_files() {
    local dir="${CTX}/system_files/$1"
    if [[ -d "${dir}" ]]; then
        cp -a "${dir}/." /
    fi
}

# Shared layer first, then the image's own layer.
copy_files shared
run_dir "${CTX}/build_files/shared"

copy_files "${IMAGE_NAME}"
run_dir "${CTX}/build_files/${IMAGE_NAME}"

# Platform overlay (for example droidc) on top of the image's own layer.
IMAGE_PLATFORM="${IMAGE_PLATFORM:-}"
export IMAGE_PLATFORM
if [[ -n "${IMAGE_PLATFORM}" ]]; then
    if [[ ! -d "${CTX}/build_files/platforms/${IMAGE_PLATFORM}" ]]; then
        echo "No build_files/platforms/${IMAGE_PLATFORM}/ directory: unknown platform '${IMAGE_PLATFORM}'" >&2
        exit 1
    fi
    copy_files "platforms/${IMAGE_PLATFORM}"
    run_dir "${CTX}/build_files/platforms/${IMAGE_PLATFORM}"
fi

# Branding last, so it describes the finished image.
bash "${CTX}/build_files/os-release.sh"

bash "${CTX}/build_files/cleanup.sh"
