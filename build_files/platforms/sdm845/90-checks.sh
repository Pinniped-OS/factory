#!/usr/bin/env bash
# SDM845 overlay: fail the build if the image can't boot an SDM845 phone, or
# ships firmware it may not redistribute (factory#81).
set -euo pipefail

fail() { echo "sdm845 check failed: $*" >&2; exit 1; }

mapfile -t kernels < <(ls /usr/lib/modules)
[[ ${#kernels[@]} -eq 1 ]] || fail "expected one kernel, found: ${kernels[*]:-none}"
kver="${kernels[0]}"
mods="/usr/lib/modules/${kver}"
echo "kernel ${kver}"

[[ -e "${mods}/vmlinuz" ]] || fail "no vmlinuz for ${kver}"
[[ -e "${mods}/initramfs.img" ]] || fail "no initramfs for ${kver}"
rpm -q --qf '%{VENDOR} %{PACKAGER}\n' kernel-core | grep -qi -e copr -e pocketblue \
    || fail "kernel-core isn't the SDM845 kernel from Pocketblue's Copr"

for board in sdm845-oneplus-enchilada sdm845-oneplus-fajita sdm845-xiaomi-beryllium-ebbg sdm845-xiaomi-beryllium-tianma; do
    [[ -s "${mods}/dtb/qcom/${board}.dtb" ]] || fail "no ${board}.dtb in ${mods}/dtb/qcom"
done

# Drivers the OnePlus 6 can't run without, built in or as modules.
for mod in msm panel-samsung-sofef00 rmi_core qcom_q6v5_mss qcom_q6v5_pas ath10k_snoc ufs-qcom qcom_rpmh; do
    pattern="/${mod//[-_]/[-_]}\.ko"
    grep -Eq "${pattern}" "${mods}/modules.builtin" "${mods}/modules.dep" \
        || fail "kernel ${kver} has no ${mod} driver"
done

for unit in rmtfs tqftpserv qbootctl hexagonrpcd-sdsp droid-juicer pinniped-sdm845-remoteproc; do
    systemctl is-enabled --quiet "${unit}.service" || fail "${unit}.service is not enabled"
done
systemctl is-enabled --quiet "q6voiced@$(systemd-escape oneplus,enchilada).service" \
    || fail "q6voiced isn't enabled for the OnePlus 6"
[[ -r /etc/q6voiced/oneplus,enchilada.conf ]] || fail "no q6voiced config for the OnePlus 6"
grep -qx 'hexagonrpcd_fw_dir=/var/lib/droid-juicer/sensors' /usr/share/hexagonrpcd/hexagonrpcd-sdsp.conf \
    || fail "hexagonrpcd doesn't look for the sensor libraries where droid-juicer puts them"
for pkg in alsa-ucm-mobility-sdm845 hexagonrpc libssc bootmac q6voiced droid-juicer qcom-firmware; do
    rpm -q "${pkg}" >/dev/null || fail "${pkg} is not installed"
done

sensor_repo='copr:copr.fedorainfracloud.org:group_mobility:common'
[[ "$(dnf -q repoquery --installed --queryformat '%{from_repo}' iio-sensor-proxy)" == "${sensor_repo}" ]] \
    || fail "iio-sensor-proxy isn't installed from the Mobility SIG Copr"
readelf -d /usr/libexec/iio-sensor-proxy | grep -E '\(NEEDED\).*Shared library: \[libssc\.so(\.[0-9]+)*\]' >/dev/null \
    || fail "iio-sensor-proxy isn't linked to libssc"

[[ "$(readlink /usr/lib/firmware/updates)" == /var/lib/firmware-extract ]] \
    || fail "/usr/lib/firmware/updates doesn't point at droid-juicer's output"
if find /usr/lib/firmware -ipath '*qcom/sdm845/oneplus*' -print -quit | grep -q .; then
    fail "OnePlus firmware is in /usr; it comes from the phone on first boot"
fi
compgen -G '/usr/lib/firmware/qcom/a630_sqe.fw*' >/dev/null || fail "no Adreno 630 firmware from qcom-firmware"

echo "SDM845 checks passed"
