#!/usr/bin/env bash
# Tests boot-test.sh's firmware choice (EDK2, or on armhf U-Boot's EFI when
# EDK2 is missing) and its per-arch checks against a fake QEMU that writes a
# canned serial log. Seconds to run, no QEMU or image needed. The real boots
# are build.yml's Debian job (amd64, arm64) and arm32-spike.yml (armhf).
#
#   bash tests/debian/boot-test-firmware.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

# The fake QEMU: records its arguments, then writes the serial log a boot
# under the firmware it was given would (FAKE_RESULT picks how it ends) and
# stays up until boot-test.sh kills it, like the real one.
cat > "${work}/qemu" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$@" > "${FAKE_ARGS}"
log=
for a in "$@"; do [[ "${a}" == file:* && -z "${log}" ]] && log="${a#file:}"; done
# With a QMP socket asked for, answer screendump with FAKE_SCREEN's frame.
for a in "$@"; do
    if [[ "${a}" == unix:*qmp.sock,* ]]; then
        sock="${a#unix:}"
        python3 "${FAKE_QMP}" serve "${sock%%,*}" "${FAKE_SCREEN:-console}" &
    fi
done
if printf '%s\n' "$@" | grep -qx -- -bios; then
    printf 'U-Boot 2025.10\nScanning bootdev virtio-blk#31.bootdev:\n' >> "${log}"
    vendor='Das U-Boot'
else
    printf 'UEFI firmware (version  built at 15:40:28)\nBdsDxe: starting Boot0001\n' >> "${log}"
    vendor='EDK II'
fi
vendor="${FAKE_VENDOR:-${vendor}}"
case "${FAKE_RESULT:-ok}" in
    ok)
        cat >> "${log}" <<LOG
[    0.000000] Linux version 7.3.6+deb14-${FAKE_FLAVOUR:-armmp} (debian-kernel@lists.debian.org)
[    0.000000] efi: EFI v2.10 by ${vendor}
[    0.000000] Kernel command line: initrd=\\EFI\\Linux\\x rw composefs.digest=v1-sha512-12:abc console=ttyAMA0,115200n8
[  OK  ] Finished bootc-root-setup.service - bootc setup root.
${FAKE_WELCOME-Welcome to Pinniped OS ${FAKE_NAME:-Monk} forky!}
pinniped login:
LOG
        [[ -z "${FAKE_OS_RELEASE:-}" ]] || printf '== boot-test: os-release: Pinniped OS %s forky ==\n' "${FAKE_OS_RELEASE}" >> "${log}"
        flathub="${FAKE_FLATHUB-Finished}"
        [[ -z "${flathub}" ]] || printf '[  OK  ] %s pinniped-flathub-setup.service - Add Flathub as a system Flatpak remote.\n' "${flathub}" >> "${log}"
        [[ -z "${FAKE_UNIT:-}" ]] || printf '[  OK  ] Started %s - Light Display Manager.\n' "${FAKE_UNIT}" >> "${log}"
        # What the session's report ends with (WANT_SESSION).
        case "${FAKE_SESSION:-}" in
            up) printf '== boot-test: session ==\nshell unit: lomiri.service, restarts: 0\n== boot-test: session up: lomiri.service ==\n== boot-test: end ==\n' >> "${log}" ;;
            failed) printf '== boot-test: session ==\nshell unit: none\n== boot-test: session failed ==\n== boot-test: end ==\n' >> "${log}" ;;
        esac
        ;;
    panic) printf '[    3.0] Kernel panic - not syncing: VFS\n' >> "${log}" ;;
    nothing) printf 'No more bootdevs\nUEFI Interactive Shell v2.2\n' >> "${log}" ;;
esac
sleep 60 &
trap 'kill $(jobs -p) 2>/dev/null' EXIT TERM
wait
FAKE
chmod +x "${work}/qemu"

touch "${work}/disk.raw"
printf 'code\n' > "${work}/CODE.fd"
printf 'vars\n' > "${work}/VARS.fd"
printf 'uboot\n' > "${work}/u-boot.bin"

failures=0
# run NAME EXPECT(pass|fail) FIRMWARE_ARG_EXPECTED(-bios|pflash|none) [VAR=value...]
run() {
    local name="$1" expect="$2" want="$3" status=0
    shift 3
    rm -f "${work}/args"
    env QEMU="${work}/qemu" FAKE_ARGS="${work}/args" FAKE_QMP="${here}/test_screen.py" POLL=0.2 BOOT_TIMEOUT=20 ARCH=armhf \
        AAVMF_CODE="${work}/CODE.fd" AAVMF_VARS="${work}/VARS.fd" UBOOT_BIN="${work}/u-boot.bin" \
        EFI_CODE="${work}/CODE.fd" EFI_VARS="${work}/VARS.fd" \
        "$@" bash "${here}/boot-test.sh" "${work}/disk.raw" "${work}/boot.log" > "${work}/out" 2>&1 || status=$?
    local got=none
    if [[ -f "${work}/args" ]]; then
        if grep -qx -- -bios "${work}/args"; then got=-bios
        elif grep -q -- 'if=pflash' "${work}/args"; then got=pflash
        fi
    fi
    if { [[ "${expect}" == pass ]] && ((status != 0)); } ||
        { [[ "${expect}" == fail ]] && ((status == 0)); } ||
        [[ "${got}" != "${want}" ]]; then
        echo "FAIL: ${name}: exit ${status}, firmware ${got} (wanted ${expect}, ${want})"
        sed 's/^/    /' "${work}/out"
        failures=$((failures + 1))
    else
        echo "ok: ${name}"
    fi
}

run "auto picks EDK2 when it is there" pass pflash
grep -q 'snapshot=on' "${work}/args" || { echo "FAIL: the disk isn't opened with snapshot=on"; failures=$((failures + 1)); }
grep -q '::notice::Booting .* with EDK2' "${work}/out" || { echo "FAIL: no notice naming EDK2"; failures=$((failures + 1)); }
run "auto falls back to U-Boot without EDK2's CODE" pass -bios AAVMF_CODE="${work}/missing.fd"
grep -q "::warning::EDK2 .* missing: booting through U-Boot's EFI" "${work}/out" || { echo "FAIL: no fallback warning"; failures=$((failures + 1)); }
grep -q "with U-Boot's EFI" "${work}/out" || { echo "FAIL: the result doesn't name U-Boot"; failures=$((failures + 1)); }
run "auto falls back to U-Boot with an empty EDK2 VARS" pass -bios AAVMF_VARS=/dev/null
run "auto fails with no firmware at all" fail none AAVMF_CODE="${work}/missing.fd" UBOOT_BIN="${work}/missing.bin"
run "uboot is used when asked, even with EDK2 there" pass -bios FIRMWARE=uboot
run "edk2 asked for but missing fails, no fallback" fail none FIRMWARE=edk2 AAVMF_CODE="${work}/missing.fd"
run "uboot asked for but missing fails" fail none FIRMWARE=uboot UBOOT_BIN="${work}/missing.bin"
run "an unknown FIRMWARE fails" fail none FIRMWARE=bios
run "a kernel panic under EDK2 fails, no U-Boot retry" fail pflash FAKE_RESULT=panic
run "a kernel started by the other firmware fails" fail -bios FIRMWARE=uboot FAKE_VENDOR='EDK II'
run "firmware with nothing to boot fails fast" fail -bios FIRMWARE=uboot FAKE_RESULT=nothing
grep -q 'found nothing to boot' "${work}/out" || { echo "FAIL: no firmware failure message"; failures=$((failures + 1)); }

# amd64 and arm64: EDK2 only, on PCI virtio devices, with their own kernel.
run "amd64 boots EDK2 with the amd64 kernel" pass pflash ARCH=amd64 FAKE_FLAVOUR=amd64
grep -qx 'q35' "${work}/args" || { echo "FAIL: amd64 isn't on the q35 machine"; failures=$((failures + 1)); }
grep -q 'virtio-blk-pci' "${work}/args" || { echo "FAIL: amd64 disk isn't virtio-blk-pci"; failures=$((failures + 1)); }
run "amd64 accepts Ubuntu's branded EDK2" pass pflash ARCH=amd64 FAKE_FLAVOUR=amd64 FAKE_VENDOR='Ubuntu distribution of EDK II'
run "arm64 boots EDK2 with the arm64 kernel" pass pflash ARCH=arm64 FAKE_FLAVOUR=arm64
grep -q 'virtio-net-pci,romfile=,' "${work}/args" || { echo "FAIL: arm64 NIC still asks for an option ROM"; failures=$((failures + 1)); }
grep -qx 'virt' "${work}/args" || { echo "FAIL: arm64 isn't on the virt machine"; failures=$((failures + 1)); }
run "amd64 with the armhf kernel fails" fail pflash ARCH=amd64
run "arm64 without EDK2 fails, no U-Boot fallback" fail none ARCH=arm64 EFI_CODE="${work}/missing.fd"
run "U-Boot asked for on amd64 fails" fail none ARCH=amd64 FIRMWARE=uboot

# Flathub, which the first boot adds everywhere but on armhf.
run "amd64 without Flathub fails" fail pflash ARCH=amd64 FAKE_FLAVOUR=amd64 FAKE_FLATHUB= BOOT_TIMEOUT=3
grep -q "didn't add Flathub" "${work}/out" || { echo "FAIL: no failure message for a missing Flathub"; failures=$((failures + 1)); }
run "arm64 whose Flathub setup failed fails" fail pflash ARCH=arm64 FAKE_FLAVOUR=arm64 FAKE_FLATHUB='Failed to start'
grep -q "Flathub couldn't be added" "${work}/out" || { echo "FAIL: no failure message for a failed Flathub setup"; failures=$((failures + 1)); }
run "armhf needs no Flathub" pass pflash FAKE_FLATHUB=

# Images other than Monk: their own name, and the login screen they must start.
run "another image passes with its own name" pass pflash PRETTY_NAME=Weddell FAKE_NAME=Weddell
run "the wrong image's name fails" fail pflash PRETTY_NAME=Weddell
run "a graphical image passes once its login screen starts" pass pflash \
    PRETTY_NAME=Weddell FAKE_NAME=Weddell WANT_UNIT=lightdm.service FAKE_UNIT=lightdm.service
run "a graphical image without its login screen fails" fail pflash \
    PRETTY_NAME=Weddell FAKE_NAME=Weddell WANT_UNIT=lightdm.service BOOT_TIMEOUT=3
grep -q "lightdm.service didn't start" "${work}/out" || { echo "FAIL: no login screen failure message"; failures=$((failures + 1)); }

# WANT_FRAME: the login screen must draw, on a display the machine is given.
weddell=(PRETTY_NAME=Weddell FAKE_NAME=Weddell WANT_UNIT=lightdm.service FAKE_UNIT=lightdm.service ARCH=arm64 FAKE_FLAVOUR=arm64 HAVE_KVM=1)
run "a login screen that drew passes" pass pflash "${weddell[@]}" WANT_FRAME=1 FAKE_SCREEN=desktop
grep -qx 'virtio-gpu-pci' "${work}/args" || { echo "FAIL: WANT_FRAME gives the machine no display"; failures=$((failures + 1)); }
grep -q 'colours sampled' "${work}/out" || { echo "FAIL: no report of what the screen shows"; failures=$((failures + 1)); }
[[ -s "${work}/boot.ppm" ]] || { echo "FAIL: the frame isn't kept beside the log"; failures=$((failures + 1)); }
# The diagnostic unit reaches systemd as SMBIOS credentials, and is a unit systemd can parse a command from.
unit="$(sed -n 's/^type=11,value=io\.systemd\.credential\.binary:systemd\.extra-unit\.boot-test-diag\.service=//p' "${work}/args" | base64 -d)"
grep -qx 'ExecStart=/bin/sh /run/credentials/@system/boot-test-diag.sh' <<<"${unit}" || { echo "FAIL: WANT_FRAME passes no diagnostic unit"; failures=$((failures + 1)); }
sed -n 's/^type=11,value=io\.systemd\.credential\.binary:boot-test-diag\.sh=//p' "${work}/args" | base64 -d > "${work}/diag.sh"
sh -n "${work}/diag.sh" && grep -q '== boot-test: end ==' "${work}/diag.sh" || { echo "FAIL: the diagnostic script isn't a shell script that ends its report"; failures=$((failures + 1)); }
sed -n 's/^type=11,value=io\.systemd\.credential\.binary:systemd\.unit-dropin\.graphical\.target=//p' "${work}/args" | base64 -d |
    grep -qx 'Wants=boot-test-name.service boot-test-diag.service' || { echo "FAIL: nothing starts the diagnostic unit"; failures=$((failures + 1)); }
# systemd's greeting can get lost on the console: the image then still says
# its name through a unit of its own, and a wrong or missing name still fails.
run "a lost greeting passes when os-release has the name" pass pflash "${weddell[@]}" WANT_FRAME=1 FAKE_SCREEN=desktop FAKE_WELCOME= FAKE_OS_RELEASE=Weddell
unit="$(sed -n 's/^type=11,value=io\.systemd\.credential\.binary:systemd\.extra-unit\.boot-test-name\.service=//p' "${work}/args" | base64 -d)"
grep -qx 'ExecStart=/bin/sh /run/credentials/@system/boot-test-name.sh' <<<"${unit}" || { echo "FAIL: WANT_FRAME passes no unit that says the image's name"; failures=$((failures + 1)); }
sed -n 's/^type=11,value=io\.systemd\.credential\.binary:boot-test-name\.sh=//p' "${work}/args" | base64 -d > "${work}/name.sh"
sh -n "${work}/name.sh" && grep -q 'PRETTY_NAME' "${work}/name.sh" || { echo "FAIL: the name script doesn't read PRETTY_NAME"; failures=$((failures + 1)); }
run "a lost greeting with the wrong name fails" fail pflash "${weddell[@]}" WANT_FRAME=1 FAKE_SCREEN=desktop FAKE_WELCOME= FAKE_OS_RELEASE=Monk NAME_TIMEOUT=2
run "no name at all fails" fail pflash "${weddell[@]}" WANT_FRAME=1 FAKE_SCREEN=desktop FAKE_WELCOME= NAME_TIMEOUT=2
grep -q "didn't report its PRETTY_NAME" "${work}/out" || { echo "FAIL: no failure message for a missing name"; failures=$((failures + 1)); }
run "a screen still on the text console fails" fail pflash "${weddell[@]}" WANT_FRAME=1 FAKE_SCREEN=console BOOT_TIMEOUT=3
grep -q 'The login screen drew nothing' "${work}/out" || { echo "FAIL: no failure message for an empty screen"; failures=$((failures + 1)); }
run "a display that can't be read fails" fail pflash "${weddell[@]}" WANT_FRAME=1 FAKE_SCREEN=refuse BOOT_TIMEOUT=3
# Without KVM the screen isn't checked, and the test says so.
run "WANT_FRAME without KVM passes on the login screen's unit alone" pass pflash "${weddell[@]}" WANT_FRAME=1 FAKE_SCREEN=console HAVE_KVM=0
grep -q 'No KVM: not checking the screen' "${work}/out" || { echo "FAIL: no notice that the screen wasn't checked"; failures=$((failures + 1)); }
if grep -q 'virtio-gpu' "${work}/args"; then echo "FAIL: a display device for a screen that isn't checked"; failures=$((failures + 1)); fi
run "without WANT_FRAME the machine has no display device" pass pflash "${weddell[@]}"
if grep -q 'virtio-gpu' "${work}/args"; then echo "FAIL: a display device without WANT_FRAME"; failures=$((failures + 1)); fi
if grep -q 'smbios' "${work}/args"; then echo "FAIL: a diagnostic unit without WANT_FRAME"; failures=$((failures + 1)); fi
run "WANT_FRAME on armhf fails" fail none WANT_FRAME=1

# WANT_SESSION: a user is logged in and the shell must come up, stay up and draw.
run "a session that came up and drew passes" pass pflash "${weddell[@]}" WANT_SESSION=1 FAKE_SESSION=up FAKE_SCREEN=desktop
grep -q 'shell unit: lomiri.service, restarts: 0' "${work}/out" || { echo "FAIL: the session's report isn't printed"; failures=$((failures + 1)); }
unit="$(sed -n 's/^type=11,value=io\.systemd\.credential\.binary:systemd\.extra-unit\.boot-test-login\.service=//p' "${work}/args" | base64 -d)"
grep -qx 'Before=display-manager.service' <<<"${unit}" || { echo "FAIL: the user isn't added before the display manager starts"; failures=$((failures + 1)); }
sed -n 's/^type=11,value=io\.systemd\.credential\.binary:boot-test-login\.sh=//p' "${work}/args" | base64 -d > "${work}/login.sh"
sh -n "${work}/login.sh" && grep -q 'autologin-user=boottest' "${work}/login.sh" || { echo "FAIL: the login script doesn't set up an automatic login"; failures=$((failures + 1)); }
sed -n 's/^type=11,value=io\.systemd\.credential\.binary:boot-test-diag\.sh=//p' "${work}/args" | base64 -d > "${work}/diag.sh"
sh -n "${work}/diag.sh" && grep -q '== boot-test: session up: ' "${work}/diag.sh" || { echo "FAIL: the session script isn't a shell script that reports the session"; failures=$((failures + 1)); }
sed -n 's/^type=11,value=io\.systemd\.credential\.binary:systemd\.unit-dropin\.graphical\.target=//p' "${work}/args" | base64 -d |
    grep -qx 'Wants=boot-test-name.service boot-test-diag.service boot-test-login.service' || { echo "FAIL: nothing starts the login unit"; failures=$((failures + 1)); }
run "a session that didn't stay up fails" fail pflash "${weddell[@]}" WANT_SESSION=1 FAKE_SESSION=failed FAKE_SCREEN=desktop
grep -q "The shell didn't come up and stay up" "${work}/out" || { echo "FAIL: no failure message for a session that failed"; failures=$((failures + 1)); }
run "a session with no report fails" fail pflash "${weddell[@]}" WANT_SESSION=1 FAKE_SCREEN=desktop SESSION_TIMEOUT=2
grep -q "The session's report didn't come" "${work}/out" || { echo "FAIL: no failure message for a missing report"; failures=$((failures + 1)); }
run "a session that came up on an empty screen fails" fail pflash "${weddell[@]}" WANT_SESSION=1 FAKE_SESSION=up FAKE_SCREEN=console BOOT_TIMEOUT=3
grep -q 'The session drew nothing' "${work}/out" || { echo "FAIL: no failure message for a session that drew nothing"; failures=$((failures + 1)); }
run "WANT_SESSION without KVM is skipped" pass none "${weddell[@]}" WANT_SESSION=1 HAVE_KVM=0
grep -q 'No KVM: not checking the session either' "${work}/out" || { echo "FAIL: no notice that the session wasn't checked"; failures=$((failures + 1)); }
run "an unknown ARCH fails" fail none ARCH=riscv64

if ((failures)); then
    echo "${failures} check(s) failed"
    exit 1
fi
echo "All firmware selection checks passed"
