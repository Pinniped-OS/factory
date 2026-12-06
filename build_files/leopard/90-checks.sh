#!/usr/bin/env bash
# Leopard's third-party package checks (factory#117). Fails the build unless:
#   - every installed package signed by a Terra or ublue-os/bazzite key is on
#     that repository's allowlist (origin by signing key, since the
#     repositories are gone by now),
#   - each of them is byte for byte a file that passes rpm -K against the
#     pinned key, and nothing else,
#   - no repository file, release package, key file or dnf cache for them is
#     left in the image, and neither key is in the image's RPM keyring.
set -euo pipefail

# shellcheck source=build_files/leopard/lib/third-party.sh
source "${CTX:-/ctx}/build_files/leopard/lib/third-party.sh"

fail() { echo "check failed: $*" >&2; exit 1; }

work="${THIRD_PARTY_WORK}"
verified="${work}/verified"
keyrings="$(mktemp -d)"
trap 'rm -rf "${keyrings}"' EXIT

terra_fpr="$(terra_fingerprint)"
make_keyring "${THIRD_PARTY_KEYS}/RPM-GPG-KEY-terra${RELEASE}" "${terra_fpr}" "${keyrings}/terra" \
    || fail "the vendored Terra key doesn't match its pinned fingerprint"
make_keyring "${THIRD_PARTY_KEYS}/RPM-GPG-KEY-copr-ublue-os-bazzite" "${BAZZITE_FINGERPRINT}" "${keyrings}/bazzite" \
    || fail "the vendored ublue-os/bazzite key doesn't match its pinned fingerprint"
terra_id="$(key_id "${terra_fpr}")"
bazzite_id="$(key_id "${BAZZITE_FINGERPRINT}")"

on_list() {
    local pkg="$1" item; shift
    for item in "$@"; do
        if [[ "${item}" == "${pkg}" ]]; then return 0; fi
    done
    return 1
}

# Header digests of the files that were checked before install.
declare -A file_for=()
shopt -s nullglob
for rpm in "${verified}"/*.rpm; do
    file_for["$(rpm -qp --nosignature --qf '%{SHA256HEADER}' "${rpm}")"]="${rpm}"
done
shopt -u nullglob

count=0
while read -r name nevra digest signature; do
    signer="$(signer_key_id "${signature}")"
    case "${signer}" in
    "${terra_id}") repo=terra; fpr="${terra_fpr}"; allowed=("${TERRA_PACKAGES[@]}") ;;
    "${bazzite_id}") repo=bazzite; fpr="${BAZZITE_FINGERPRINT}"; allowed=("${BAZZITE_PACKAGES[@]}") ;;
    *) continue ;;
    esac
    on_list "${name}" "${allowed[@]}" \
        || fail "${nevra} is signed by the ${repo} key but isn't on its allowlist"
    file="${file_for[${digest}]:-}"
    [[ -n "${file}" ]] || fail "${nevra} (${repo}) doesn't match any package checked at install"
    check_rpm "${file}" "${keyrings}/${repo}" "${fpr}" \
        || fail "${file##*/} doesn't pass rpm -K against the pinned ${repo} key"
    echo "Third-party package ${nevra}: ${repo} key, rpm -K OK"
    count=$((count + 1))
done < <(rpm -qa --qf "%{NAME} %{NEVRA} %{SHA256HEADER} ${SIGNER_QF}\n")

# Every checked file was installed.
(( count == ${#file_for[@]} )) \
    || fail "${#file_for[@]} packages were checked at install but ${count} are installed"

# Nothing left of the repositories.
for dir in /etc/yum.repos.d /usr/share/dnf5/repos.d /etc/dnf /etc/pki/rpm-gpg; do
    [[ -d "${dir}" ]] || continue
    left="$(grep -rIl -e fyralabs -e terra -e ublue-os -e bazzite "${dir}" 2>/dev/null || true)"
    [[ -z "${left}" ]] || fail "third-party repository or key files left in the image: ${left//$'\n'/ }"
done
for pkg in terra-release terra-gpg-keys; do
    if rpm -q "${pkg}" >/dev/null 2>&1; then fail "${pkg} must not be installed"; fi
done
repos="$(dnf -q repolist --all 2>/dev/null || true)"
for repo in "${THIRD_PARTY_REPOS[@]}"; do
    if grep -qw -- "${repo}" <<< "${repos}"; then fail "dnf still knows the ${repo} repository"; fi
    if compgen -G "/var/cache/libdnf5/${repo}-*" >/dev/null; then
        fail "dnf cache for ${repo} left in /var/cache/libdnf5"
    fi
done

# The image doesn't trust either key for later installs.
keys="$(rpmkeys --list 2>/dev/null | awk '{ print toupper($1) }')"
for fpr in "${terra_fpr}" "${BAZZITE_FINGERPRINT}"; do
    if grep -qx "${fpr}" <<< "${keys}"; then fail "key ${fpr} is in the image's RPM keyring"; fi
done

echo "Leopard third-party checks passed: ${count} packages from Terra and ublue-os/bazzite"
