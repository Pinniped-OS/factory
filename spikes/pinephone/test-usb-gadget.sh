#!/usr/bin/env bash
# Runs phosh/pinephone-usb-gadget against a fake configfs and UDC directory and
# checks what it writes. It cannot show that a phone enumerates; that needs a
# phone and a cable. factory#251.
#
#   test-usb-gadget.sh [GADGET-SCRIPT]
set -euo pipefail

script="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/phosh/pinephone-usb-gadget}"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1" >&2; fails=$((fails + 1)); }
check() { # description command...
    local d="$1"; shift
    if "$@"; then ok "${d}"; else bad "${d}"; fi
}
run() { GADGET_CONFIGFS="${work}/cfg" GADGET_UDC_DIR="${work}/udc" GADGET_NO_MODPROBE=1 GADGET_NO_MOUNT=1 "$@"; }
g="${work}/cfg/usb_gadget/pinephone"

mkdir -p "${work}/cfg" "${work}/udc"
touch "${work}/udc/musb-hdrc.2.auto"
out="$(run "${script}")"
check "binds the controller" grep -qx 'musb-hdrc.2.auto' "${g}/UDC"
check "says what it bound" grep -q 'bound to musb-hdrc.2.auto' <<< "${out}"
check "ids" test "$(cat "${g}/idVendor")/$(cat "${g}/idProduct")" = 0x1d6b/0x0104
check "ethernet function addresses" test "$(cat "${g}/functions/ecm.usb0/host_addr")" = 02:70:69:6e:6e:01 -a "$(cat "${g}/functions/ecm.usb0/dev_addr")" = 02:70:69:6e:6e:02
check "ethernet linked into the configuration" test "$(readlink "${g}/configs/c.1/ecm.usb0")" = "${g}/functions/ecm.usb0"
check "serial linked into the configuration" test "$(readlink "${g}/configs/c.1/acm.GS0")" = "${g}/functions/acm.GS0"

echo "changed" > "${g}/idProduct"
out="$(run "${script}")"
check "a second run leaves a bound gadget alone" test "$(cat "${g}/idProduct")" = changed
check "a second run says so" grep -q 'already bound' <<< "${out}"

# NetworkManager's own udev rule leaves gadget interfaces unmanaged; ours must come
# after it (85) and undo that for usb0 only.
here="$(dirname "${script}")"
rules="${here}/86-pinephone-usb.rules"
check "the udev rule runs after NetworkManager's" test "$(basename "${rules}" | cut -c1-2)" -gt 85
check "and manages usb0 again" grep -q 'KERNEL=="usb0".*NM_UNMANAGED}="0"' "${rules}"
check "and is installed in the image" grep -q '86-pinephone-usb.rules /usr/lib/udev/rules.d/' "${here}/Containerfile"

rm -rf "${work}/cfg" "${work}/udc"
mkdir -p "${work}/cfg" "${work}/udc"
if err="$(GADGET_WAIT=2 run "${script}" 2>&1)"; then bad "no controller is a failure"; else ok "no controller is a failure"; fi
check "it says why" grep -q 'no USB device controller' <<< "${err}"

((fails == 0)) || { echo "${fails} failed" >&2; exit 1; }
echo "all passed"
