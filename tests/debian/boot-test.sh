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
# in os-release (default Monk): systemd greets with it once, and a boot with a
# display prints it again, since kernel messages share the console and a
# greeting can get lost among them. WANT_UNIT names a unit systemd must also
# report started on the console, such as a graphical image's login screen. On
# amd64 and arm64 the first boot must also have added Flathub as a Flatpak
# remote (armhf has neither). With
# WANT_FRAME=1 the machine also gets a display (virtio-gpu) and, once that
# unit has started, its screen must show more than a text console does: the
# login screen drew (screen.py; the frame is kept beside the log as .ppm).
# That needs KVM: without it the screen is not checked, and the test says so.
# WANT_SESSION=1 goes past the login screen, on a boot of its own: a user is
# added to this boot only and LightDM logs them in, and the shell's own unit
# in that user's session must come up, stay up without a restart, and draw.
# It checks the session and nothing else, and like the screen it needs KVM.
# The disk is opened with snapshot=on, so a boot never changes it and each
# boot sees the install.
set -euo pipefail

DISK="${1:?disk image}"
LOG="${2:-boot.log}"
ARCH="${ARCH:?ARCH must be amd64, arm64 or armhf}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-1500}"
POLL="${POLL:-10}"
WANT_FRAME="${WANT_FRAME:-0}"
WANT_SESSION="${WANT_SESSION:-0}"
[[ "${WANT_SESSION}" != 1 ]] || WANT_FRAME=1
# How long the session may take to come up after WANT_UNIT started, in seconds.
SESSION_TIMEOUT="${SESSION_TIMEOUT:-600}"
FRAME="${LOG%.log}.ppm"
# A console on the framebuffer has two or three colours.
FRAME_COLOURS="${FRAME_COLOURS:-16}"
# How long after WANT_UNIT started the screen may take to draw, in seconds.
FRAME_TIMEOUT="${FRAME_TIMEOUT:-300}"
# How long after WANT_UNIT started the image's name may take to reach the log.
NAME_TIMEOUT="${NAME_TIMEOUT:-30}"
here="$(cd "$(dirname "$0")" && pwd)"
FIRMWARE="${FIRMWARE:-auto}"
UBOOT="${UBOOT_BIN:-/usr/lib/u-boot/qemu_arm/u-boot.bin}"

# HAVE_KVM=1 or 0 says so without looking, for boot-test-firmware.sh.
kvm() {
    case "${HAVE_KVM:-}" in
        1) return 0 ;;
        0) return 1 ;;
    esac
    [[ -r /dev/kvm && -w /dev/kvm ]]
}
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
fi
if [[ "${WANT_FRAME}" == 1 ]] && ! kvm; then
    # Lomiri gives Mir ten seconds to start and aborts if it hasn't (qtmir's
    # waitForMirStartup). Under emulation it hasn't, so an empty screen there
    # says nothing about the image.
    echo "::notice::No KVM: not checking the screen (Lomiri's ten seconds for Mir to start are too few under emulation)"
    WANT_FRAME=0
    if [[ "${WANT_SESSION}" == 1 ]]; then
        echo "::notice::No KVM: not checking the session either"
        exit 0
    fi
fi
if [[ "${WANT_FRAME}" == 1 ]]; then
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
    # Says the image's name a second time (see PRETTY_NAME above).
    cat > "${work}/name.service" <<'UNIT'
[Unit]
Description=Boot test: the image's name
Before=display-manager.service
[Service]
Type=oneshot
StandardOutput=journal+console
ExecStart=/bin/sh /run/credentials/@system/boot-test-name.sh
UNIT
    cat > "${work}/name.sh" <<'NAME'
. /usr/lib/os-release
echo "== boot-test: os-release: ${PRETTY_NAME} =="
NAME
    cat > "${work}/diag.sh" <<'DIAG'
counted() { sed -E 's/^\[[^]]*\] //' "$1" | sort | uniq -c | sort -rn | head -n "$2"; }
sleep 60
echo "== boot-test: login screen =="
systemctl --no-pager --lines=0 status display-manager.service
loginctl --no-pager list-sessions
ls -l /dev/dri /sys/class/drm 2>&1
journalctl -b --no-pager -o cat -k | grep -iE 'drm|virtio.gpu|simple-framebuffer|fbcon' | tail -n 30
ls /usr/lib/*/mir/server-platform 2>&1
journalctl -b --no-pager -o cat -u display-manager.service | tail -n 60
for f in /var/log/lightdm/*.log; do
  echo "-- $f, first lines"; head -n 150 "$f"
  echo "-- $f, every line counted"; counted "$f" 60
done
echo "-- journal, warnings and worse"; journalctl -b --no-pager -o short-monotonic -p warning | tail -n 80
echo "== boot-test: end =="
DIAG
    if [[ "${WANT_SESSION}" == 1 ]]; then
        # Before the display manager starts: a user, and LightDM told to log
        # them in. /etc and /var are written on this boot's snapshot only.
        cat > "${work}/login.service" <<'UNIT'
[Unit]
Description=Boot test: a user for LightDM to log in
Before=display-manager.service
After=systemd-sysusers.service systemd-tmpfiles-setup.service
[Service]
Type=oneshot
StandardOutput=journal+console
ExecStart=/bin/sh /run/credentials/@system/boot-test-login.sh
UNIT
        cat > "${work}/login.sh" <<'LOGIN'
set -e
useradd --create-home --shell /bin/bash boottest
mkdir -p /etc/lightdm/lightdm.conf.d
printf '[Seat:*]\nautologin-user=boottest\nautologin-user-timeout=0\n' > /etc/lightdm/lightdm.conf.d/90-boot-test.conf
echo "== boot-test: user added =="
LOGIN
        # Replaces the login screen's report: what the session did.
        cat > "${work}/diag.sh" <<'DIAG'
uid="$(id -u boottest)"
user() { runuser -u boottest -- env XDG_RUNTIME_DIR="/run/user/${uid}" "$@"; }
shell_unit() {
  user systemctl --user list-units --plain --no-legend --state=active 'lomiri*.service' 2>/dev/null |
    awk '$1 ~ /^lomiri(-full-greeter|-full-shell|-shell)?\.service$/ { print $1; exit }'
}
unit=
for _ in $(seq 60); do
  unit="$(shell_unit)"
  [ -z "${unit}" ] || break
  sleep 5
done
# Up is not enough: it must stay up.
[ -z "${unit}" ] || sleep 60
echo "== boot-test: session =="
loginctl --no-pager list-sessions
user systemctl --user --no-pager list-units 'lomiri*' 2>&1
restarts=
[ -z "${unit}" ] || restarts="$(user systemctl --user show -P NRestarts "${unit}")"
echo "shell unit: ${unit:-none}, restarts: ${restarts:-unknown}, active now: $(shell_unit)"
pgrep -u boottest -a -x lomiri || echo "no lomiri process for boottest"
echo "-- the session's warnings and worse, counted"
journalctl -b --no-pager -o cat _UID="${uid}" -p warning | sort | uniq -c | sort -rn | head -n 40
echo "-- display manager"
journalctl -b --no-pager -o cat -u display-manager.service | tail -n 30
for f in /var/log/lightdm/*.log; do echo "-- $f, last lines"; tail -n 40 "$f"; done
if [ -n "${unit}" ] && [ "${restarts}" = 0 ] && [ "$(shell_unit)" = "${unit}" ] && pgrep -u boottest -x lomiri > /dev/null; then
  echo "== boot-test: session up: ${unit} =="
else
  echo "== boot-test: session failed =="
fi
echo "== boot-test: end =="
DIAG
        display_args+=(
            -smbios "type=11,value=io.systemd.credential.binary:systemd.extra-unit.boot-test-login.service=$(base64 -w0 "${work}/login.service")"
            -smbios "type=11,value=io.systemd.credential.binary:boot-test-login.sh=$(base64 -w0 "${work}/login.sh")"
        )
        printf '[Unit]\nWants=boot-test-name.service boot-test-diag.service boot-test-login.service\n' > "${work}/diag.conf"
    else
        printf '[Unit]\nWants=boot-test-name.service boot-test-diag.service\n' > "${work}/diag.conf"
    fi
    display_args+=(
        -smbios "type=11,value=io.systemd.credential.binary:systemd.extra-unit.boot-test-name.service=$(base64 -w0 "${work}/name.service")"
        -smbios "type=11,value=io.systemd.credential.binary:boot-test-name.sh=$(base64 -w0 "${work}/name.sh")"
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
    if grep -a -q -E '== boot-test: (login screen|session) ==' "${LOG}"; then
        echo "--- what the login screen logged ---"
        sed 's/\r//' "${LOG}" | sed -n '/== boot-test: login screen ==/,/== boot-test: end ==/p' | cut -c1-400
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
grep -a -q -E "Linux version [^ ]*${flavour}" "${LOG}" ||
    fail "The image's ${flavour#-} kernel didn't boot"
if [[ "${ARCH}" != armhf ]]; then
    # The service fails unless `flatpak remote-add` worked. It can finish
    # after the console login starts.
    until grep -a -q -E 'Finished .*pinniped-flathub-setup' "${LOG}"; do
        ! grep -a -q -E 'Failed to start .*pinniped-flathub-setup' "${LOG}" || fail "Flathub couldn't be added as a Flatpak remote"
        ((SECONDS < deadline)) || fail "The first boot didn't add Flathub as a Flatpak remote"
        kill -0 "${qemu}" 2>/dev/null || fail "QEMU exited before Flathub was added"
        sleep "${POLL}"
    done
fi
if [[ -n "${WANT_UNIT:-}" ]]; then
    # It can start after the console login does.
    while ! grep -a -q -E "Started .*${WANT_UNIT//./\\.}" "${LOG}"; do
        ((SECONDS < deadline)) || fail "${WANT_UNIT} didn't start"
        kill -0 "${qemu}" 2>/dev/null || fail "QEMU exited before ${WANT_UNIT} started"
        sleep "${POLL}"
    done
fi
# After WANT_UNIT, which starts once a boot with a display has said its name.
# The journal passes that line on to the console, so allow it a moment.
name_deadline=$((SECONDS + (WANT_FRAME == 1 ? NAME_TIMEOUT : 0)))
until grep -a -q "Pinniped OS ${PRETTY_NAME:-Monk} ${RELEASE:-forky}" "${LOG}"; do
    ((SECONDS < name_deadline)) || fail "The image didn't report its PRETTY_NAME"
    sleep 1
done
if [[ "${WANT_SESSION}" == 1 ]]; then
    session_deadline=$((SECONDS + SESSION_TIMEOUT))
    ((session_deadline < deadline)) || session_deadline=${deadline}
    until grep -a -q -E '== boot-test: session (up: .*|failed) ==' "${LOG}"; do
        ((SECONDS < session_deadline)) || fail "The session's report didn't come within ${SESSION_TIMEOUT}s"
        kill -0 "${qemu}" 2>/dev/null || fail "QEMU exited before the session's report"
        sleep "${POLL}"
    done
    sed 's/\r//' "${LOG}" | sed -n '/== boot-test: session ==/,/== boot-test: end ==/p' | cut -c1-400
    grep -a -q '== boot-test: session up: ' "${LOG}" ||
        fail "The shell didn't come up and stay up in the logged-in session"
fi
if [[ "${WANT_FRAME}" == 1 ]]; then
    # The login screen draws some time after its service starts, but not
    # long after: don't sit out the boot's whole allowance on an empty one.
    drew="login screen"
    [[ "${WANT_SESSION}" != 1 ]] || drew="session"
    frame_deadline=$((SECONDS + FRAME_TIMEOUT))
    ((frame_deadline < deadline)) || frame_deadline=${deadline}
    shot=
    while :; do
        if shot="$(python3 "${here}/screen.py" "${work}/qmp.sock" "${FRAME}" 2>&1)" &&
            [[ "${shot}" =~ ^[0-9]+x[0-9]+\ ([0-9]+)$ ]] && ((BASH_REMATCH[1] > FRAME_COLOURS)); then
            echo "The screen shows ${shot% *} with ${shot#* } colours sampled"
            break
        fi
        ((SECONDS < frame_deadline)) || fail "The ${drew} drew nothing: the screen shows '${shot}', want more than ${FRAME_COLOURS} colours"
        kill -0 "${qemu}" 2>/dev/null || fail "QEMU exited before the ${drew} drew"
        sleep "${POLL}"
    done
fi

echo "Booted to a login prompt with ${firmware_name} in ${SECONDS}s:"
grep -a -E 'efi: EFI v|Linux version|Kernel command line|bootc-root-setup|Welcome to|login:' "${LOG}" | sed 's/\r//'
