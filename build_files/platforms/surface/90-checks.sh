#!/usr/bin/env bash
# Surface overlay: fail the build unless the image runs the linux-surface
# kernel from the Mobility SIG's Surface Copr, can boot it with bootc, and has
# the userspace that drives Surface touch and pen (factory#86).
#
# The Copr's kernel follows linux-surface out of tree and can lag Fedora's.
# If it stalls, this must fail rather than publish Fedora's kernel by accident.
set -euo pipefail

# shellcheck source=build_files/platforms/surface/lib/surface.sh
source "${CTX:-/ctx}/build_files/platforms/surface/lib/surface.sh"

fail() { echo "surface check failed: $*" >&2; exit 1; }

surface_arch_supported || fail "not an x86_64 build"

# The repository file allows exactly the packages lib/surface.sh names, and
# wins over Fedora.
repo_file=/usr/share/dnf5/repos.d/mobility-surface.repo
[[ -r "${repo_file}" ]] || fail "no ${repo_file}"
include="$(sed -n 's/^includepkgs=//p' "${repo_file}")"
want="$(IFS=,; echo "${SURFACE_PACKAGES[*]}")"
[[ "${include}" == "${want}" ]] || fail "${repo_file} includepkgs is '${include}', lib/surface.sh says '${want}'"
grep -qx 'priority=50' "${repo_file}" || fail "${repo_file} lost its priority, so Fedora's kernel would win"
grep -qx "gpgkey=file://${SURFACE_KEY}" "${repo_file}" || fail "${repo_file} doesn't use the vendored key"
grep -qx 'gpgcheck=1' "${repo_file}" || fail "${repo_file} doesn't check signatures"

# Exactly one kernel, the Copr's, ready for bootc.
mapfile -t kernels < <(ls /usr/lib/modules)
[[ ${#kernels[@]} -eq 1 ]] || fail "expected one kernel, found: ${kernels[*]:-none}"
kver="${kernels[0]}"
mods="/usr/lib/modules/${kver}"
echo "kernel ${kver}"
[[ "${kver}" == *.surface.* ]] || fail "kernel ${kver} isn't a linux-surface build"
[[ "$(rpm -q kernel-core | wc -l)" -eq 1 ]] || fail "more than one kernel-core: $(rpm -q kernel-core | tr '\n' ' ')"
[[ -e "${mods}/vmlinuz" ]] || fail "no vmlinuz for ${kver}"
[[ -s "${mods}/initramfs.img" ]] || fail "no initramfs for ${kver}"
leftover="$(find /boot -mindepth 1 -print -quit)"
[[ -z "${leftover}" ]] || fail "/boot isn't empty (${leftover}); bootc writes it, the image must not"

# Every package the overlay takes from the Copr came from it, signed by the
# pinned key. Checked by repository and key, not by vendor: the Mobility
# SIG's other Coprs share the vendor string.
for pkg in "${SURFACE_PACKAGES[@]}"; do
    if ! rpm -q "${pkg}" >/dev/null 2>&1; then
        # libwacom-utils is only synced when the image already had it.
        [[ "${pkg}" == libwacom-utils ]] && continue
        fail "${pkg} is not installed"
    fi
    from="$(dnf -q repoquery --installed --queryformat '%{from_repo}' "${pkg}")"
    [[ "${from}" == "${SURFACE_REPO}" ]] || fail "${pkg} came from ${from:-unknown}, not ${SURFACE_REPO}"
    sig="$(rpm -q --qf '%{RSAHEADER:pgpsig}' "${pkg}")"
    [[ "${sig,,}" == *"key id ${SURFACE_KEYID}"* ]] \
        || fail "${pkg} isn't signed by the Surface Copr key ${SURFACE_KEYID} (${sig})"
done
[[ "$(rpm -q --qf '%{VERSION}-%{RELEASE}' libwacom)" == *.surface.* ]] || fail "libwacom isn't the linux-surface build"

# What bootc's composefs root needs from the kernel and the initramfs.
for opt in EROFS_FS OVERLAY_FS FS_VERITY BLK_DEV_LOOP; do
    grep -Eq "^CONFIG_${opt}=[ym]$" "${mods}/config" || fail "kernel ${kver} has no CONFIG_${opt}"
done
initrd="$(lsinitrd "${mods}/initramfs.img")" || fail "can't list the initramfs"
grep -q 'ostree-prepare-root' <<< "${initrd}" || fail "the initramfs has no ostree-prepare-root"
for mod in erofs overlay loop; do
    if ! grep -Eq "/${mod}\.ko" <<< "${initrd}" && ! grep -Eq "/${mod}\.ko" "${mods}/modules.builtin"; then
        fail "the initramfs has no ${mod} module, so it can't mount the composefs root"
    fi
done

# The linux-surface drivers: Surface Aggregator (keyboard, battery, tablet
# mode and the Book's detach on newer models), IPTS and ITHC touch and pen,
# and IPU3 for the Pro 4 to 6 and Book 1 and 2 cameras.
for mod in surface_aggregator surface_aggregator_registry surface_aggregator_hub \
    surface_aggregator_tabletsw surface_hid surface_hid_core surface_kbd surface_dtx \
    surface_battery surface_charger surface_gpe ipts ithc intel-thc ipu3-cio2; do
    pattern="/${mod//[-_]/[-_]}\.ko"
    grep -Eq "${pattern}" "${mods}/modules.builtin" "${mods}/modules.dep" \
        || fail "kernel ${kver} has no ${mod} driver"
done

# iptsd starts from udev, one instance per touch controller, so there is no
# unit to enable: the rule and the template must be there and not masked.
for f in /usr/lib/udev/rules.d/50-iptsd.rules /usr/lib/systemd/system/iptsd@.service; do
    [[ -s "${f}" ]] || fail "no ${f}"
done
[[ ! -e /etc/udev/rules.d/50-iptsd.rules ]] || fail "/etc/udev/rules.d/50-iptsd.rules overrides iptsd's rule"
[[ ! -e /etc/systemd/system/iptsd@.service ]] || fail "iptsd@.service is masked or overridden in /etc"
grep -q 'SYSTEMD_WANTS}+="iptsd@' /usr/lib/udev/rules.d/50-iptsd.rules || fail "iptsd's udev rule doesn't start iptsd"
[[ -x /usr/bin/iptsd-check-device && -x /usr/bin/iptsd ]] || fail "iptsd isn't executable"

for pkg in libcamera libcamera-ipa pipewire-plugin-libcamera; do
    rpm -q "${pkg}" >/dev/null || fail "${pkg} is not installed"
done

# The downgraded libwacom and the kernel must leave the dependencies whole.
dnf check || fail "dnf check found problems with the installed packages"

echo "Surface checks passed"
