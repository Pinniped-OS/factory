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

# The initramfs is scoped to the phones (90-pinniped-sdm845.conf); the generic
# one was 275 MB. Android's boot partition here is 64 MiB for the kernel,
# DTB and initramfs together, and the gzipped kernel with its DTB and header
# took 18.9 MiB in the aboot trial (factory#254), leaving 45 MiB. 44 MiB keeps
# about a MiB for the kernel to grow. bootc also copies the initramfs into
# /boot for every deployment.
initramfs="${mods}/initramfs.img"
initramfs_max=$((44 * 1024 * 1024))
initramfs_size="$(stat -c %s "${initramfs}")"
echo "initramfs ${initramfs_size} bytes (at most ${initramfs_max})"
((initramfs_size <= initramfs_max)) \
    || fail "the initramfs is ${initramfs_size} bytes, more than ${initramfs_max}; it won't fit a 64 MiB boot partition with the kernel"
listing="$(lsinitrd "${initramfs}")" || fail "lsinitrd can't read ${initramfs}"
dracut_modules="$(sed -n '/^dracut modules:$/,/^=\{10,\}$/p' <<<"${listing}")"
for dmod in ostree bootc drm kernel-modules rootfs-block; do
    grep -qx "${dmod}" <<<"${dracut_modules}" || fail "the initramfs has no ${dmod} dracut module"
done
firmware="$(awk '$NF ~ /^usr\/lib\/firmware\/./ && $1 !~ /^d/ { print $NF; if (++n == 5) exit }' <<<"${listing}")"
[[ -z "${firmware}" ]] || fail "the initramfs carries firmware, which nothing in it needs: ${firmware//$'\n'/ }"
# The boot path: UFS storage, the root file systems and composefs, the
# display and panel, and the touchscreen. Each is a module in the initramfs or
# built into the kernel.
for mod in ufs-qcom ufshcd-core phy-qcom-qmp-ufs sd_mod xfs ext4 erofs overlay loop msm panel-samsung-sofef00 rmi_core; do
    pattern="/${mod//[-_]/[-_]}\.ko"
    grep -Eq "${pattern}(\.(xz|zst|gz))?$" <<<"${listing}" || grep -Eq "${pattern}$" "${mods}/modules.builtin" \
        || fail "the initramfs has no ${mod}, as a module or built in"
done
kernel_from="$(rpm -q --qf '%{VENDOR} %{PACKAGER}\n' kernel-core)"
case "${SDM845_KERNEL:-copr}" in
    copr)
        grep -qi -e copr -e pocketblue <<<"${kernel_from}" \
            || fail "kernel-core isn't the SDM845 kernel from Pocketblue's Copr: ${kernel_from}"
        ;;
    fedora)
        grep -qi -e copr -e pocketblue <<<"${kernel_from}" \
            && fail "SDM845_KERNEL=fedora, but kernel-core came from the Copr: ${kernel_from}"
        grep -q '^Fedora Project' <<<"${kernel_from}" \
            || fail "SDM845_KERNEL=fedora, but kernel-core isn't Fedora's: ${kernel_from}"
        [[ "$(grep -c '^excludepkgs=kernel\*$' /usr/share/dnf5/repos.d/pocketblue.repo)" == 3 ]] \
            || fail "SDM845_KERNEL=fedora, but the Pocketblue repos can still supply a kernel"
        ;;
    *) fail "SDM845_KERNEL must be copr or fedora, not '${SDM845_KERNEL}'" ;;
esac
grep -qx "SDM845_KERNEL=${SDM845_KERNEL:-copr}" /usr/share/pinniped-os/sdm845-kernel \
    || fail "/usr/share/pinniped-os/sdm845-kernel doesn't record SDM845_KERNEL"
if [[ -n "${SDM845_DEVICETREE:-}" ]]; then
    cmp -s "${mods}/devicetree" "${mods}/dtb/qcom/${SDM845_DEVICETREE}.dtb" \
        || fail "the deployment's devicetree isn't ${SDM845_DEVICETREE}.dtb"
else
    [[ ! -e "${mods}/devicetree" ]] || fail "devicetree is set but SDM845_DEVICETREE is empty"
fi

for board in sdm845-oneplus-enchilada sdm845-oneplus-fajita sdm845-xiaomi-beryllium-ebbg sdm845-xiaomi-beryllium-tianma; do
    [[ -s "${mods}/dtb/qcom/${board}.dtb" ]] || fail "no ${board}.dtb in ${mods}/dtb/qcom"
done

# Drivers the OnePlus 6 can't run without, built in or as modules.
for mod in msm panel-samsung-sofef00 rmi_core qcom_q6v5_mss qcom_q6v5_pas ath10k_snoc ufs-qcom qcom_rpmh; do
    pattern="/${mod//[-_]/[-_]}\.ko"
    grep -Eq "${pattern}" "${mods}/modules.builtin" "${mods}/modules.dep" \
        || fail "kernel ${kver} has no ${mod} driver"
done

for unit in rmtfs tqftpserv qbootctl hexagonrpcd-sdsp droid-juicer pinniped-sdm845-firmware-names pinniped-sdm845-remoteproc; do
    systemctl is-enabled --quiet "${unit}.service" || fail "${unit}.service is not enabled"
done
systemctl is-enabled --quiet "q6voiced@$(systemd-escape oneplus,enchilada).service" \
    || fail "q6voiced isn't enabled for the OnePlus 6"
[[ -r /etc/q6voiced/oneplus,enchilada.conf ]] || fail "no q6voiced config for the OnePlus 6"
hx_dropin=/usr/lib/systemd/system/hexagonrpcd-sdsp.service.d/10-pinniped-sensors.conf
grep -qx 'ExecStart=/usr/bin/hexagonrpcd .* -R /var/lib/droid-juicer/sensors' "${hx_dropin}" \
    || fail "hexagonrpcd doesn't serve the sensor files where droid-juicer puts them"
grep -qx 'ExecStartPre=+-/usr/libexec/pinniped-os/sdm845-sensors-prepare' "${hx_dropin}" \
    || fail "hexagonrpcd doesn't prepare the sensor files first"
[[ -x /usr/libexec/pinniped-os/sdm845-sensors-prepare ]] || fail "sdm845-sensors-prepare isn't executable"
grep -q 'ENV{IIO_SENSOR_PROXY_TYPE}+="ssc-accel ssc-proximity"' /usr/lib/udev/rules.d/90-pinniped-sdm845-sensors.rules \
    || fail "iio-sensor-proxy isn't asked for the accelerometer and proximity sensor"
grep -q 'ENV{ACCEL_MOUNT_MATRIX}=' /usr/lib/udev/rules.d/90-pinniped-sdm845-sensors.rules \
    || fail "no accelerometer mount matrix for the OnePlus 6"
wp_conf=/usr/share/wireplumber/wireplumber.conf.d/51-pinniped-sdm845.conf
grep -q 'api.alsa.period-size = 4096' "${wp_conf}" && grep -q 'audio.format *= "S16LE"' "${wp_conf}" \
    || fail "WirePlumber isn't set up for the ADSP (16-bit, 4096-frame periods)"
grep -qx 'CriticalPowerAction=PowerOff' /etc/UPower/UPower.conf.d/50-pinniped-sdm845.conf \
    || fail "UPower won't power off at critical battery"
for pkg in alsa-ucm-mobility-sdm845 hexagonrpc libssc bootmac q6voiced droid-juicer qcom-firmware; do
    rpm -q "${pkg}" >/dev/null || fail "${pkg} is not installed"
done

[[ -x /usr/bin/nfctool ]] || fail "nfctool is missing or not executable"
[[ -x /usr/libexec/nfc/neard && -r /usr/lib/systemd/system/neard.service ]] \
    || fail "neard or its systemd service is missing"
grep -Fqx 'SystemdService=neard.service' /usr/share/dbus-1/system-services/org.neard.service \
    || fail "the system bus can't activate neard"

sensor_repo='copr:copr.fedorainfracloud.org:group_mobility:common'
[[ "$(dnf -q repoquery --installed --queryformat '%{from_repo}' iio-sensor-proxy)" == "${sensor_repo}" ]] \
    || fail "iio-sensor-proxy isn't installed from the Mobility SIG Copr"
readelf -d /usr/libexec/iio-sensor-proxy | grep -E '\(NEEDED\).*Shared library: \[libssc\.so(\.[0-9]+)*\]' >/dev/null \
    || fail "iio-sensor-proxy isn't linked to libssc"

# Pocketblue's only device karg; bootc reads kargs.d at install and upgrade.
grep -q '"init_on_alloc=0"' /usr/lib/bootc/kargs.d/10-sdm845.toml \
    || fail "init_on_alloc=0 isn't in the SDM845 kargs.d"

# No SIM must not keep ModemManager from starting.
for d in /etc/systemd/system /usr/lib/systemd/system; do
    [[ ! -e "${d}/ModemManager.service.requires/msm-modem-uim-selection.service" ]] \
        || fail "ModemManager requires msm-modem-uim-selection (${d}), so it won't start without a SIM"
done
grep -qx 'Wants=msm-modem-uim-selection.service' /usr/lib/systemd/system/ModemManager.service.d/10-pinniped-uim-selection.conf \
    || fail "ModemManager doesn't pull in msm-modem-uim-selection"
grep -Fqx 'ACTION!="remove", SUBSYSTEM=="wwan", KERNEL=="wwan*at*", ENV{ID_MM_PORT_IGNORE}="1"' \
    /usr/lib/udev/rules.d/78-mm-ignore-wwan-at.rules \
    || fail "ModemManager isn't told to ignore the rpmsg AT ports"

# Upstream device trees ask for the firmware under linux-firmware's names;
# droid-juicer writes sdm845-mainline's, so both get linked before use.
[[ -x /usr/libexec/pinniped-os/sdm845-firmware-names ]] \
    || fail "sdm845-firmware-names is missing or not executable"
grep -q 'Before=.*pinniped-sdm845-remoteproc.service.*display-manager.service' \
    /usr/lib/systemd/system/pinniped-sdm845-firmware-names.service \
    || fail "pinniped-sdm845-firmware-names doesn't run before the remote processors and the greeter"

# The RTC can't be set, so the clock is kept as an offset from it.
[[ -x /usr/libexec/pinniped-os/sdm845-clock ]] || fail "sdm845-clock is missing or not executable"
for unit in pinniped-sdm845-clock.service pinniped-sdm845-clock-save.timer; do
    systemctl is-enabled --quiet "${unit}" || fail "${unit} isn't enabled"
done

# The IPA has to be bound before the modem boots, once /var has its firmware.
[[ -x /usr/libexec/pinniped-os/sdm845-remoteproc-start ]] \
    || fail "sdm845-remoteproc-start is missing or not executable"
grep -q 'Before=.*ModemManager.service' /usr/lib/systemd/system/pinniped-sdm845-remoteproc.service \
    || fail "pinniped-sdm845-remoteproc doesn't run before ModemManager"

# The sensors need hexagonrpcd started when /dev/fastrpc-sdsp appears, not
# at boot, and iio-sensor-proxy started after it.
grep -q 'SYSTEMD_WANTS}+="hexagonrpcd-sdsp.service"' /usr/lib/udev/rules.d/90-pinniped-sdm845-sensors.rules \
    || fail "no udev rule starts hexagonrpcd-sdsp for /dev/fastrpc-sdsp"
grep -qx 'After=hexagonrpcd-sdsp.service' /usr/lib/systemd/system/iio-sensor-proxy.service.d/10-pinniped-sensors.conf \
    || fail "iio-sensor-proxy isn't ordered after hexagonrpcd-sdsp"

[[ "$(readlink /usr/lib/firmware/updates)" == /var/lib/firmware-extract ]] \
    || fail "/usr/lib/firmware/updates doesn't point at droid-juicer's output"
if find /usr/lib/firmware -ipath '*qcom/sdm845/oneplus*' -print -quit | grep -q .; then
    fail "OnePlus firmware is in /usr; it comes from the phone on first boot"
fi
compgen -G '/usr/lib/firmware/qcom/a630_sqe.fw*' >/dev/null || fail "no Adreno 630 firmware from qcom-firmware"

echo "SDM845 checks passed"
