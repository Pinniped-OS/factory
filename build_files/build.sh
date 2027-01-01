#!/usr/bin/env bash
# Apply one phase of the Fedora Containerfile build. The stage's inputs
# are mounted at /ctx and the scripts for each phase run in name order.
set -euo pipefail

CTX=/ctx
export CTX

apply_files() {
    local layer="$1" script
    local scripts="${CTX}/build_files/${layer}"
    local files="${CTX}/system_files/${layer}"
    if [[ ! -d "${scripts}" ]]; then
        echo "No build_files/${layer}/ directory" >&2
        exit 1
    fi
    if [[ -d "${files}" ]]; then
        cp -a "${files}/." /
    fi
    shopt -s nullglob
    for script in "${scripts}"/*.sh; do
        echo "::group:: ${script#"${CTX}"/}"
        bash "${script}"
        echo "::endgroup::"
    done
    shopt -u nullglob
}

# rpm, useradd and fontconfig write this into the package database, /etc/shadow
# and the font caches in place of the current time, so that a day with no
# updates makes the same files, and the same layers, as the day before
# (.github/scripts/rechunk.sh). Any fixed day does. Not for "packages", where
# rpmbuild takes the date from the changelog.
if [[ "${1:-}" != packages ]]; then
    export SOURCE_DATE_EPOCH=1767225600 # 2026-01-01
fi

case "${1:-}" in
    shared) apply_files shared ;;
    variant)
        : "${IMAGE_NAME:?IMAGE_NAME must be set, for example monk or harbor}"
        apply_files "${IMAGE_NAME}"
        ;;
    # In a stage of its own: rebuild the packages a variant patches, one
    # build_files/<IMAGE_NAME>/<package>/build.sh each, leaving RPMs in /out.
    packages)
        : "${IMAGE_NAME:?IMAGE_NAME must be set, for example monk or harbor}"
        mkdir -p /out
        shopt -s nullglob
        for script in "${CTX}/build_files/${IMAGE_NAME}"/*/build.sh; do
            echo "::group:: ${script#"${CTX}"/}"
            bash "${script}"
            echo "::endgroup::"
        done
        ;;
    overlay)
        rebuilt=(/var/cache/pinniped-rebuilt/*.rpm)
        if [[ -f "${rebuilt[0]}" ]]; then
            dnf -y install "${rebuilt[@]}"
            # What a rebuilt package brought back, or put its own file over.
            again="${CTX}/build_files/${IMAGE_NAME}/after-rebuild/files.sh"
            if [[ -f "${again}" ]]; then
                bash "${again}"
            fi
        fi
        if [[ -n "${IMAGE_PLATFORM:-}" ]]; then
            apply_files "platforms/${IMAGE_PLATFORM}"
        fi
        ;;
    finalize)
        bash "${CTX}/build_files/signing.sh"
        bash "${CTX}/build_files/os-release.sh"
        bash "${CTX}/build_files/cleanup.sh"
        bash "${CTX}/build_files/checks.sh"
        ;;
    *)
        echo "Usage: $0 {shared|variant|packages|overlay|finalize}" >&2
        exit 2
        ;;
esac
