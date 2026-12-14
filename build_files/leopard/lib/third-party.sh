#!/usr/bin/env bash
# shellcheck disable=SC2034 # The variables are for the scripts that source this.
# Leopard's third-party RPM sources (factory#117), shared by 20-handheld.sh,
# which installs from them, and 90-checks.sh, which checks what shipped.
# Sourced, not run: build.sh only runs build_files/leopard/*.sh.
#
# Two repositories, each with an allowlist of exactly the packages factory#117
# names. The allowlist is the repository's includepkgs, so dnf can't see any
# other package in it: not as an install, not as a dependency, not as a
# replacement for a Fedora package. Bazzite takes Mesa, Xwayland, WirePlumber,
# BlueZ, gamescope and MangoHud from Terra; Leopard takes them from Fedora.
#
# The signing keys are vendored in build_files/leopard/keys/ and pinned by
# fingerprint here. The repositories exist only in a scratch directory for the
# download, the packages are verified against the pinned keys alone, and the
# keys never enter the image's RPM keyring (docs/variants.md).

# Terra (Fyra Labs). One key per Fedora release, RPM-GPG-KEY-terra<release>.
# Cross-checked against Fedora's distribution-gpg-keys and terrapkg/packages.
# A new release needs its key vendored and pinned here, or the build fails.
declare -A TERRA_FINGERPRINTS=(
    [45]=C2AC02124AF114F086592E3C8DDE7D14C1C23D8C
)
TERRA_PACKAGES=(
    inputplumber
    powerstation
    steamos-manager-powerstation
    gamescope-session
    gamescope-session-steam
    gamescope-session-ogui-steam
    opengamepadui
    powerbuttond
)

# The ublue-os/bazzite Copr. Copr makes one key per project; it is trusted
# only because it came from the Copr backend over HTTPS. Expires 2030-12-16.
BAZZITE_FINGERPRINT=8560F745E51CA98A2DBF3221545AB72FCAB8B8EA
BAZZITE_PACKAGES=(
    jupiter-fan-control
    jupiter-hw-support
    galileo-mura
    steamdeck-dsp
)
# The Copr has no fedora-<release>-aarch64 chroot.
BAZZITE_ARCHES=(x86_64)

THIRD_PARTY_KEYS="${CTX:-/ctx}/build_files/leopard/keys"
# Scratch space for the build: /tmp is a tmpfs mount that never reaches the
# image, and cleanup.sh empties it after 90-checks.sh has run.
THIRD_PARTY_WORK=/tmp/pinniped-leopard-third-party
THIRD_PARTY_REPOS=(pinniped-leopard-terra pinniped-leopard-bazzite)

# Published, but not installable with the allowlist on this arch. Prints the
# reason, or nothing. Widening an allowlist to fix one of these is a change
# to factory#117's scope, not a build fix.
skip_reason() {
    local arch="$1" pkg="$2"
    case "${pkg}" in
    steamdeck-dsp)
        echo "it needs ladspa-noise-suppression-for-voice, which Fedora ${RELEASE} doesn't ship and the allowlist doesn't include"
        return ;;
    esac
    if [[ "${arch}" == aarch64 ]]; then
        case "${pkg}" in
        gamescope-session-steam | gamescope-session-ogui-steam | steamos-manager-powerstation)
            echo "it needs the steam RPM, and Leopard's aarch64 Steam is Valve's launcher under FEX"
            return ;;
        esac
    fi
}

terra_fingerprint() {
    local fpr="${TERRA_FINGERPRINTS[${RELEASE}]:-}"
    [[ -n "${fpr}" ]] || {
        echo "No Terra key pinned for Fedora ${RELEASE}: vendor RPM-GPG-KEY-terra${RELEASE} in build_files/leopard/keys/ and pin it in build_files/leopard/lib/third-party.sh" >&2
        return 1
    }
    echo "${fpr}"
}

# The last 16 hex digits of a fingerprint: the key ID rpm prints for a
# signature, lower case.
key_id() {
    local fpr="${1,,}"
    echo "${fpr: -16}"
}

# Fails unless the file holds exactly one public key and it has the pinned
# fingerprint, as both gpg and rpm read it. Then imports it into a keyring
# that holds nothing else, for rpmkeys --dbpath.
make_keyring() {
    local file="$1" expected="${2^^}" db="$3" gnupg pubs fprs
    [[ -r "${file}" ]] || { echo "Missing key ${file}" >&2; return 1; }

    gnupg="$(mktemp -d)"
    pubs="$(GNUPGHOME="${gnupg}" gpg --batch --quiet --show-keys --with-colons "${file}" 2>/dev/null | grep -c '^pub:' || true)"
    fprs="$(GNUPGHOME="${gnupg}" gpg --batch --quiet --show-keys --with-colons "${file}" 2>/dev/null \
        | awk -F: '/^pub:/ { want = 1; next } want && /^fpr:/ { print $10; want = 0 }')"
    rm -rf "${gnupg}"
    if [[ "${pubs}" != 1 || "${fprs}" != "${expected}" ]]; then
        echo "${file}: expected one key, ${expected}; found ${pubs:-0}: ${fprs:-none}" >&2
        return 1
    fi

    rm -rf "${db}"
    mkdir -p "${db}"
    rpmkeys --dbpath="${db}" --import "${file}"
    fprs="$(rpmkeys --dbpath="${db}" --list | awk '{ print toupper($1) }')"
    if [[ "${fprs}" != "${expected}" ]]; then
        echo "${file}: rpm imported ${fprs:-nothing}, expected ${expected}" >&2
        return 1
    fi
}

# The key ID of an installed package's header signature, or "none".
SIGNER_QF='%|RSAHEADER?{%{RSAHEADER:pgpsig}}:{%|DSAHEADER?{%{DSAHEADER:pgpsig}}:{none}|}|'
signer_key_id() {
    sed -n 's/.*Key ID \([0-9a-f]\{16\}\).*/\1/p; t; s/.*/none/p' <<< "$1"
}

# rpm -K against one keyring, and the file must carry a signature by the
# expected key: rpm -K alone passes an unsigned package on its digests.
check_rpm() {
    local file="$1" keyring="$2" expected="${3,,}" out
    out="$(rpmkeys --dbpath="${keyring}" --checksig --verbose "${file}" 2>&1)" || {
        echo "${out}" >&2
        return 1
    }
    if ! grep -q "signature, key fingerprint: ${expected}: OK" <<< "${out}"; then
        echo "${out}" >&2
        echo "${file##*/} isn't signed by ${expected}" >&2
        return 1
    fi
}
