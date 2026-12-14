#!/usr/bin/env bash
# Runs phosh/pinephone-shotgun against a fake /sys and /proc and checks what it
# writes and, more to the point, what it never touches: only the Wi-Fi SDIO host
# (1c10000.mmc), the USB controller and its PHY may be unbound, never the card
# (1c0f000.mmc) or the eMMC (1c11000.mmc). It cannot show that an experiment
# helps; that needs a phone. factory#251.
#
#   test-shotgun.sh [SHOTGUN-SCRIPT]
set -euo pipefail

script="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/phosh/pinephone-shotgun}"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1" >&2; fails=$((fails + 1)); }
check() { # description command...
    local d="$1"; shift
    if "$@"; then ok "${d}"; else bad "${d}"; fi
}

# Only plain tools: no journalctl, dmesg, python3, lsusb or gpioinfo, so the
# test never reads the machine it runs on and the failing probes fail at once.
mkdir -p "${work}/bin"
for t in bash sh ls cat date cut tr head tail sed wc sync mkdir rm grep awk diff mountpoint timeout sleep uname find readlink; do
    ln -s "$(command -v "${t}")" "${work}/bin/${t}"
done

fake() { # DIR: a fake sysfs, procfs and state
    local d="$1" sys="$1/sys" proc="$1/proc"
    mkdir -p "${sys}/class/udc/musb-hdrc.2.auto" "${sys}/class/power_supply/usb" "${sys}/class/extcon/extcon0" \
        "${sys}/devices/platform/soc/1c19000.usb/musb-hdrc.2.auto" "${sys}/bus/sdio/devices" \
        "${sys}/bus/platform/devices/1c10000.mmc" "${sys}/bus/platform/devices/1c11000.mmc" "${sys}/bus/platform/devices/1c0f000.mmc" \
        "${sys}/bus/platform/drivers/sunxi-mmc" "${sys}/bus/platform/drivers/musb-sunxi" "${sys}/bus/platform/drivers/sun4i-usb-phy" \
        "${sys}/bus/platform/drivers/ehci-platform" "${sys}/bus/platform/drivers/ohci-platform" \
        "${sys}/kernel/config/usb_gadget/pinephone" "${proc}/device-tree" "${proc}/sys/kernel/random" "${d}/state"
    echo "not attached" > "${sys}/class/udc/musb-hdrc.2.auto/state"
    echo USB > "${sys}/class/power_supply/usb/type"
    echo 1 > "${sys}/class/power_supply/usb/online"
    echo extcon0 > "${sys}/class/extcon/extcon0/name"
    echo "USB=1" > "${sys}/class/extcon/extcon0/state"
    echo a_wait_vrise > "${sys}/devices/platform/soc/1c19000.usb/musb-hdrc.2.auto/mode"
    echo musb-hdrc.2.auto > "${sys}/kernel/config/usb_gadget/pinephone/UDC"
    echo "1.0 up" > "${proc}/uptime"
    printf 'Pine64 PinePhone\0' > "${proc}/device-tree/model"
    printf 'pine64,pinephone-1.2\0pine64,pinephone\0allwinner,sun50i-a64\0' > "${proc}/device-tree/compatible"
    echo "console=tty0" > "${proc}/cmdline"
}
run() { # DIR BOOT-ID
    echo "$2" > "$1/proc/sys/kernel/random/boot_id"
    PATH="${work}/bin" SHOTGUN_SYS="$1/sys" SHOTGUN_PROC="$1/proc" SHOTGUN_ROOT="$1/log" SHOTGUN_STATE="$1/state" \
        SHOTGUN_NO_SLEEP=1 SHOTGUN_SETTLE=0 SHOTGUN_CABLE_WAIT=2 "${script}"
}

# 1. Nothing works: every experiment runs and none succeeds.
d="${work}/one"; fake "${d}"
out="$(run "${d}" boot-1 2>&1)"
s="$(ls -d "${d}"/log/boot-001)"
check "writes a summary" test -s "${s}/SUMMARY.txt"
check "the run ends with done" grep -q 'pinephone-shotgun: done' <<< "${out}"
check "the ID-force step ran" grep -q '^usb-id-high-iscr ' "${s}/results.txt"
check "usb experiments all ran" test "$(grep -c '^usb-.* no ' "${s}/results.txt")" -ge 6
check "wifi experiments ran" grep -q '^wifi-plain ' "${s}/results.txt"
check "the Wi-Fi host was unbound" grep -qx 1c10000.mmc "${d}/sys/bus/platform/drivers/sunxi-mmc/unbind"
check "the Wi-Fi host was bound again" grep -qx 1c10000.mmc "${d}/sys/bus/platform/drivers/sunxi-mmc/bind"
check "the card and the eMMC were never named in a bind or unbind" \
    test -z "$(grep -rlE '1c0f000|1c11000' "${d}"/sys/bus/platform/drivers/ 2>/dev/null || true)"
check "the USB gadget was switched off and on" grep -q musb-hdrc.2.auto "${d}/sys/kernel/config/usb_gadget/pinephone/UDC"
check "the host controllers sharing the PHY were unbound" grep -qx 1c1a000.usb "${d}/sys/bus/platform/drivers/ehci-platform/unbind"
check "and the USB controller was rebound" grep -qx 1c19000.usb "${d}/sys/bus/platform/drivers/musb-sunxi/bind"
check "usb samples recorded" test "$(wc -l < "${s}/usb-samples.log")" -ge 6
check "dump files exist" test -s "${s}/dump/baseline-uname.txt"
check "a failing probe is recorded and the run goes on" grep -q '# exit' "${s}/dump/gpioinfo.txt"
check "steps are written before they run" grep -q 'START .* usb-softconnect' "${s}/steps.log"

# 2. The same boot does not run twice; a new boot does.
out="$(run "${d}" boot-1 2>&1)"
check "a second run in the same boot does nothing" grep -q 'already ran' <<< "${out}"
run "${d}" boot-2 > /dev/null 2>&1
check "a new boot makes a new directory" test -d "${d}/log/boot-002"

# 3. USB attached at the start: no experiment touches it.
d="${work}/two"; fake "${d}"
echo configured > "${d}/sys/class/udc/musb-hdrc.2.auto/state"
run "${d}" boot-1 > /dev/null 2>&1
s="${d}/log/boot-001"
check "an attached gadget is left alone" grep -q '^usb-baseline *UP' "${s}/results.txt"
check "no USB unbind when already attached" test ! -e "${d}/sys/bus/platform/drivers/sunxi-musb/unbind"

# 4. Wi-Fi shows up: the Wi-Fi phase stops there.
d="${work}/three"; fake "${d}"
echo configured > "${d}/sys/class/udc/musb-hdrc.2.auto/state"
touch "${d}/sys/bus/sdio/devices/mmc2:0001:1"
run "${d}" boot-1 > /dev/null 2>&1
s="${d}/log/boot-001"
check "a found SDIO device is reported" grep -q '^wifi-plain *UP' "${s}/results.txt"
check "and the later Wi-Fi experiments are skipped" test -z "$(grep '^wifi-bt' "${s}/results.txt" || true)"

# 5. Not an A64: dump only.
d="${work}/four"; fake "${d}"
printf 'linux,dummy-virt\0' > "${d}/proc/device-tree/compatible"
echo b > "${d}/proc/sys/kernel/random/boot_id"
PATH="${work}/bin" SHOTGUN_SYS="${d}/sys" SHOTGUN_PROC="${d}/proc" SHOTGUN_ROOT="${d}/log" SHOTGUN_STATE="${d}/state" \
    SHOTGUN_NO_SLEEP=1 SHOTGUN_SETTLE=0 "${script}" > /dev/null 2>&1
check "no experiments off an A64" grep -q 'experiments *skipped' "${d}/log/boot-001/results.txt"
check "and nothing was unbound" test ! -e "${d}/sys/bus/platform/drivers/sunxi-mmc/unbind"

((fails == 0)) || { echo "${fails} failed" >&2; exit 1; }
echo "all passed"
