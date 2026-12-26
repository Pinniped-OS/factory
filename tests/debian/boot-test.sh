#!/usr/bin/env bash
# Boots a disk made by `bootc install to-disk` from a Debian-lane image
# (debian/Containerfile) under UEFI in QEMU, and checks the serial log.
#
#   ARCH=armhf tests/debian/boot-test.sh disk.raw boot.log
#
# ARCH is the image's Debian arch, which picks the machine:
#
#   amd64  q35, OVMF (Ubuntu's ovmf), KVM when /dev/kvm is usable
#   arm64  virt, AAVMF (Ubuntu's qemu-efi-aarch64), KVM when usable
#   armhf  32-bit arm virt with 1 GB of RAM like the HP TouchPad, TCG
#
# On armhf the firmware is EDK2 (AAVMF32, Debian/Ubuntu's qemu-efi-arm) or
# U-Boot's EFI (qemu_arm/u-boot.bin from u-boot-qemu). EDK2 upstream is
# winding down 32-bit ARM and Debian may drop qemu-efi-arm; U-Boot still
# supports it, and its distro boot finds the ESP's EFI/BOOT/BOOTARM.EFI with
# nothing typed. amd64 and arm64 boot EDK2 only. FIRMWARE picks one:
#
#   auto   (default) EDK2 if its CODE and VARS files are there, else U-Boot
#          (armhf only)
#   edk2   EDK2 only, failing if it is missing
#   uboot  U-Boot only, failing if it is missing (armhf only)
#
# The choice is made on the files alone: a failed EDK2 boot is not retried
# under U-Boot, so a broken image can't hide behind the other firmware. CI
# boots the disk under each firmware it has, as separate steps.
#
# Passes when the kernel says it was started by the chosen firmware and the
# deployed system reaches a console login, as host `pinniped`, on a composefs
# root set up by bootc's initramfs (the kernel command line carries
# composefs.digest= and bootc-root-setup finished), with the image's own
# Debian kernel flavour (amd64, arm64 or armmp). Fails on a kernel panic,
# an emergency shell, a firmware that finds nothing to boot, or no login
# within BOOT_TIMEOUT seconds (TCG is slow). PRETTY_NAME is the image's name
# in os-release (default Monk). WANT_UNIT names a unit systemd must also report
# started on the console, such as a graphical image's login screen. With
# WANT_FRAME=1 the machine also gets a display (virtio-gpu) and, once that
# unit has started, its screen must show more than a text console does: the
# login screen drew (screen.py; the frame is kept beside the log as .ppm).
# The disk is opened with snapshot=on, so a boot never changes it and each
# boot sees the install.
set -euo pipefail

DISK="${1:?disk image}"
LOG="${2:-boot.log}"
ARCH="${ARCH:?ARCH must be amd64, arm64 or armhf}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-1500}"
POLL="${POLL:-10}"
WANT_FRAME="${WANT_FRAME:-0}"
FRAME="${LOG%.log}.ppm"
# A console on the framebuffer has two or three colours.
FRAME_COLOURS="${FRAME_COLOURS:-16}"
# How long after WANT_UNIT started the screen may take to draw, in seconds.
FRAME_TIMEOUT="${FRAME_TIMEOUT:-420}"
here="$(cd "$(dirname "$0")" && pwd)"
FIRMWARE="${FIRMWARE:-auto}"
UBOOT="${UBOOT_BIN:-/usr/lib/u-boot/qemu_arm/u-boot.bin}"

kvm() { [[ -r /dev/kvm && -w /dev/kvm ]]; }
case "${ARCH}" in
    amd64)
        QEMU="${QEMU:-qemu-system-x86_64}"
        CODE="${EFI_CODE:-/usr/share/OVMF/OVMF_CODE_4M.fd}"
        VARS_TEMPLATE="${EFI_VARS:-/usr/share/OVMF/OVMF_VARS_4M.fd}"
        machine=(-machine q35 -smp 2 -m 2048)
        disk_device=virtio-blk-pci net_device=virtio-net-pci rng_device=virtio-rng-pci
        flavour='-amd64'
        uboot_ok=false
        ;;
    arm64)
        QEMU="${QEMU:-qemu-system-aarch64}"
        CODE="${EFI_CODE:-/usr/share/AAVMF/AAVMF_CODE.fd}"
        VARS_TEMPLATE="${EFI_VARS:-/usr/share/AAVMF/AAVMF_VARS.fd}"
        machine=(-machine virt -smp 2 -m 2048)
        # Ubuntu's arm64 runners have no efi-virtio.rom (ipxe-qemu is x86
        # only there), so QEMU refuses the NIC. EDK2 has its own virtio-net
        # driver, so the option ROM isn't needed: boot without one.
        disk_device=virtio-blk-pci net_device=virtio-net-pci,romfile= rng_device=virtio-rng-pci
        flavour='-arm64'
        uboot_ok=false
        ;;
    armhf)
        QEMU="${QEMU:-qemu-system-arm}"
        CODE="${AAVMF_CODE:-/usr/share/AAVMF/AAVMF32_CODE.fd}"
        VARS_TEMPLATE="${AAVMF_VARS:-/usr/share/AAVMF/AAVMF32_VARS.fd}"
        # shellcheck disable=SC2054 # commas are QEMU's option syntax
        machine=(-machine virt,highmem=off -cpu cortex-a15 -smp 2 -m 1024)
        disk_device=virtio-blk-device net_device=virtio-net-device rng_device=virtio-rng-device
        flavour='armmp'
        uboot_ok=true
        ;;
    *)
        echo "::error::ARCH must be amd64, arm64 or armhf, not '${ARCH}'"
        exit 1
        ;;
esac
if [[ "${ARCH}" != armhf ]]; then
    if kvm; then
        machine+=(-accel kvm -cpu host)
    else
        machine+=(-accel "tcg,thread=multi" -cpu max)
    fi
fi

edk2_present() { [[ -s "${CODE}" && -r "${CODE}" && -s "${VARS_TEMPLATE}" && -r "${VARS_TEMPLATE}" ]]; }
uboot_present() { [[ -s "${UBOOT}" && -r "${UBOOT}" ]]; }

case "${FIRMWARE}" in
    auto)
        if edk2_present; then
            FIRMWARE=edk2
        elif ${uboot_ok} && uboot_present; then
            echo "::warning::EDK2 (${CODE}, ${VARS_TEMPLATE}) is missing: booting through U-Boot's EFI instead"
            FIRMWARE=uboot
        else
            echo "::error::No UEFI firmware for ${ARCH}: no EDK2 (${CODE})$(${uboot_ok} && echo " and no U-Boot (${UBOOT})")"
            exit 1
        fi
        ;;
    edk2)
        edk2_present || { echo "::error::EDK2 was asked for, but ${CODE} or ${VARS_TEMPLATE} is missing or empty"; exit 1; }
        ;;
    uboot)
        ${uboot_ok} || { echo "::error::U-Boot's EFI is only tested on armhf, not ${ARCH}"; exit 1; }
        uboot_present || { echo "::error::U-Boot was asked for, but ${UBOOT} is missing or empty"; exit 1; }
        ;;
    *)
        echo "::error::FIRMWARE must be auto, edk2 or uboot, not '${FIRMWARE}'"
        exit 1
        ;;
esac

work="$(mktemp -d)"
case "${FIRMWARE}" in
    edk2)
        cp "${VARS_TEMPLATE}" "${work}/vars.fd"
        firmware_args=(
            -drive "if=pflash,format=raw,readonly=on,file=${CODE}"
            -drive "if=pflash,format=raw,file=${work}/vars.fd"
        )
        # What the kernel's EFI code logs about the firmware that started it.
        vendor='EDK II'
        firmware_name="EDK2 (${CODE})"
        ;;
    uboot)
        firmware_args=(-bios "${UBOOT}")
        vendor='Das U-Boot'
        firmware_name="U-Boot's EFI (${UBOOT})"
        ;;
esac
display_args=(-display none)
if [[ "${WANT_FRAME}" == 1 ]]; then
    [[ "${ARCH}" != armhf ]] || { echo "::error::WANT_FRAME is for amd64 and arm64"; exit 1; }
    # -display none keeps the display device and shows it nowhere: QMP's
    # screendump reads it.
    display_args+=(-vga none -device virtio-gpu-pci -qmp "unix:${work}/qmp.sock,server=on,wait=off")
    # The serial console says a display manager started, not why its screen
    # stayed empty. systemd takes units as credentials from the firmware's
    # SMBIOS strings: add one, to this boot only, that prints what the login
    # screen logged. The disk is not changed.
    cat > "${work}/diag.service" <<'UNIT'
[Unit]
Description=Boot test: what the login screen logged
After=display-manager.service
[Service]
Type=oneshot
StandardOutput=journal+console
ExecStart=/bin/sh /run/credentials/@system/boot-test-diag.sh
UNIT
    cat > "${work}/diag.sh" <<'DIAG'
greeter=/var/log/lightdm/seat0-greeter.log
counted() { sed -E 's/^\[[^]]*\] //' "$1" | sort | uniq -c | sort -rn | head -n "$2"; }
sleep 60
echo "== boot-test: login screen =="
systemctl --no-pager --lines=0 status display-manager.service
loginctl --no-pager list-sessions
ls -l /dev/dri /sys/class/drm 2>&1
journalctl -b --no-pager -o cat -k | grep -iE 'drm|virtio.gpu|simple-framebuffer|fbcon' | tail -n 30
ls /usr/lib/*/dri /usr/lib/*/gbm /usr/lib/*/mir/server-platform 2>&1
journalctl -b --no-pager -o cat -u display-manager.service | tail -n 60
for f in /var/log/lightdm/*.log; do
  echo "-- $f, first lines"; head -n 150 "$f"
  echo "-- $f, every line counted"; counted "$f" 60
done
echo "-- journal, warnings and worse"; journalctl -b --no-pager -o short-monotonic -p warning | tail -n 80
echo "== boot-test: end =="
# EXPERIMENT (factory#179), to be removed: start the greeter again with
# rendering settings in its environment, and see which one makes it draw.
mkdir -p /run/boot-test
cp /usr/bin/lomiri-greeter-wrapper /run/boot-test/wrapper.orig
try() {
  name="$1"; shift
  { echo '#!/bin/sh'; for v in "$@"; do echo "export $v"; done
    echo 'exec /bin/sh /run/boot-test/wrapper.orig "$@"'; } > /run/boot-test/wrapper
  chmod +x /run/boot-test/wrapper
  mountpoint -q /usr/bin/lomiri-greeter-wrapper || mount --bind /run/boot-test/wrapper /usr/bin/lomiri-greeter-wrapper
  systemctl stop lightdm; : > "$greeter"; systemctl start lightdm
  echo "== boot-test: phase $name: $* =="
  sleep 50
  echo "-- phase $name: shader failures: $(grep -c 'could not create shader' "$greeter")"
  grep -vE 'uniformLocation|could not create shader|shader compilation failed|^""$|qtmir.screens|qml:|lomiri-app-launch|SessionsModel' "$greeter" | head -n 70
  echo "== boot-test: phase $name end =="
}
try debug EGL_LOG_LEVEL=debug LIBGL_DEBUG=verbose MESA_DEBUG=1
try software LIBGL_ALWAYS_SOFTWARE=1 GBM_ALWAYS_SOFTWARE=1
try kms_swrast MESA_LOADER_DRIVER_OVERRIDE=kms_swrast
echo "== boot-test: experiment end =="
DIAG
    printf '[Unit]\nWants=boot-test-diag.service\n' > "${work}/diag.conf"
    display_args+=(
        -smbios "type=11,value=io.systemd.credential.binary:systemd.extra-unit.boot-test-diag.service=$(base64 -w0 "${work}/diag.service")"
        -smbios "type=11,value=io.systemd.credential.binary:systemd.unit-dropin.graphical.target=$(base64 -w0 "${work}/diag.conf")"
        -smbios "type=11,value=io.systemd.credential.binary:boot-test-diag.sh=$(base64 -w0 "${work}/diag.sh")"
    )
fi
echo "::notice::Booting ${DISK} (${ARCH}) with ${firmware_name}"
: > "${LOG}"

"${QEMU}" \
    "${machine[@]}" \
    "${firmware_args[@]}" \
    -drive if=none,id=hd0,format=raw,snapshot=on,file="${DISK}" \
    -device "${disk_device},drive=hd0" \
    -netdev user,id=net0 -device "${net_device},netdev=net0" \
    -device "${rng_device}" \
    "${display_args[@]}" -serial "file:${LOG}" -monitor none \
    -no-reboot &
qemu=$!
trap 'kill "${qemu}" 2>/dev/null || true; rm -rf "${work}"' EXIT

fail() {
    echo "::error::${1} (firmware: ${firmware_name})"
    echo "--- key lines ---"
    sed 's/\r//' "${LOG}" | grep -a -E 'U-Boot 20|UEFI firmware|BdsDxe|Booting /|efi: EFI v|Linux version|Kernel command line|composefs|bootc|Welcome to|login:' | cut -c1-400 || true
    echo "--- last lines ---"
    tail -n 80 "${LOG}"
    if grep -a -q '== boot-test: login screen ==' "${LOG}"; then
        echo "--- what the login screen logged ---"
        sed 's/\r//' "${LOG}" | sed -n '/== boot-test: login screen ==/,/== boot-test: experiment end ==/p' | cut -c1-400
    fi
    exit 1
}

# Firmware that found nothing to boot: EDK2 drops to its shell or says so,
# U-Boot runs out of boot devices (it then sits at its prompt).
firmware_dead='UEFI Interactive Shell|No bootable option or device was found|No more bootdevs'
os_dead='Kernel panic|Entering emergency mode|You are in emergency mode|Failed to start bootc-root-setup'

deadline=$((SECONDS + BOOT_TIMEOUT))
while ((SECONDS < deadline)); do
    if grep -a -q -E 'login:' "${LOG}"; then
        break
    fi
    if ! kill -0 "${qemu}" 2>/dev/null; then
        fail "QEMU exited before a login prompt"
    fi
    if grep -a -q -E "${firmware_dead}" "${LOG}"; then
        sleep 2
        fail "The firmware found nothing to boot"
    fi
    if grep -a -q -E "${os_dead}" "${LOG}"; then
        sleep 5
        fail "The boot failed"
    fi
    sleep "${POLL}"
done
((SECONDS < deadline)) || fail "No login prompt within ${BOOT_TIMEOUT}s"

# The login prompt alone isn't enough: check which firmware started the
# kernel, and that it is the bootc deployment.
# Distributions brand it: Ubuntu's OVMF says "by Ubuntu distribution of EDK II".
grep -a -q -E "efi: EFI v[0-9.]+ by (.* )?${vendor}" "${LOG}" ||
    fail "The kernel doesn't report being started by ${vendor}"
grep -a -q -E 'Kernel command line:.*composefs\.digest=' "${LOG}" ||
    fail "The kernel command line has no composefs.digest= from bootc"
grep -a -q -E 'Finished .*bootc-root-setup' "${LOG}" ||
    fail "bootc-root-setup didn't finish in the initramfs"
grep -a -q 'pinniped login:' "${LOG}" ||
    fail "The login prompt doesn't carry the image's hostname (pinniped)"
grep -a -q "Pinniped OS ${PRETTY_NAME:-Monk} ${RELEASE:-forky}" "${LOG}" ||
    fail "systemd didn't report the image's PRETTY_NAME"
grep -a -q -E "Linux version [^ ]*${flavour}" "${LOG}" ||
    fail "The image's ${flavour#-} kernel didn't boot"
if [[ -n "${WANT_UNIT:-}" ]]; then
    # It can start after the console login does.
    while ! grep -a -q -E "Started .*${WANT_UNIT//./\\.}" "${LOG}"; do
        ((SECONDS < deadline)) || fail "${WANT_UNIT} didn't start"
        kill -0 "${qemu}" 2>/dev/null || fail "QEMU exited before ${WANT_UNIT} started"
        sleep "${POLL}"
    done
fi
if [[ "${WANT_FRAME}" == 1 ]]; then
    # The login screen draws some time after its service starts, but not
    # long after: don't sit out the boot's whole allowance on an empty one.
    frame_deadline=$((SECONDS + FRAME_TIMEOUT))
    ((frame_deadline < deadline)) || frame_deadline=${deadline}
    shot=
    while :; do
        if shot="$(python3 "${here}/screen.py" "${work}/qmp.sock" "${FRAME}" 2>&1)" &&
            [[ "${shot}" =~ ^[0-9]+x[0-9]+\ ([0-9]+)$ ]] && ((BASH_REMATCH[1] > FRAME_COLOURS)); then
            echo "The screen shows ${shot% *} with ${shot#* } colours sampled"
            break
        fi
        echo "screen at ${SECONDS}s: '${shot}' ($(grep -a -o '== boot-test: phase [^=]*' "${LOG}" | tail -n 1))"
        ((SECONDS < frame_deadline)) || fail "The login screen drew nothing: the screen shows '${shot}', want more than ${FRAME_COLOURS} colours"
        kill -0 "${qemu}" 2>/dev/null || fail "QEMU exited before the login screen drew"
        sleep "${POLL}"
    done
fi

echo "Booted to a login prompt with ${firmware_name} in ${SECONDS}s:"
grep -a -E 'efi: EFI v|Linux version|Kernel command line|bootc-root-setup|Welcome to|login:' "${LOG}" | sed 's/\r//'
