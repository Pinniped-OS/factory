#!/usr/bin/env bash
# Puts pinephone-shotgun onto a PinePhone Phosh card that was written before it
# existed, with the card's root partition mounted on this computer. Writes three
# things on the card and nothing else: the script and a state directory under
# var/lib/pinephone-shotgun, the service's unit file in the deployment's /etc,
# and the symlink that enables it. It uses the card's own bash, so the script
# needs no execute label; files made here inherit their folder's SELinux label,
# and the labels are printed. factory#251.
#
#   sudo install-shotgun-on-card.sh /run/media/USER/root [KERNEL-ARG...]
#
# Kernel arguments given after the path are added to the card's boot entry
# (boot/loader/entries/*.conf) if they are not there already.
set -euo pipefail

root="${1:?usage: install-shotgun-on-card.sh MOUNTED-ROOT-PARTITION [KERNEL-ARG...]}"
shift
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${here}/phosh/pinephone-shotgun"
[[ -s "${script}" ]] || { echo "no ${script}" >&2; exit 1; }

shopt -s nullglob
deploys=("${root}"/ostree/deploy/default/deploy/*.0)
((${#deploys[@]} == 1)) || { echo "expected one deployment in ${root}/ostree/deploy/default/deploy, found ${#deploys[@]}" >&2; exit 1; }
deploy="${deploys[0]}"
var="${root}/ostree/deploy/default/var"
[[ -f "${deploy}/usr/share/pinniped-os/pinephone-kernel" ]] || { echo "not a PinePhone card: no pinephone-kernel marker" >&2; exit 1; }
[[ -d "${deploy}/etc/systemd/system/graphical.target.wants" && -d "${var}/lib" ]] || { echo "unexpected card layout" >&2; exit 1; }

install -d "${var}/lib/pinephone-shotgun"
install -m 0755 "${script}" "${var}/lib/pinephone-shotgun/pinephone-shotgun"
cat > "${deploy}/etc/systemd/system/pinephone-shotgun.service" <<'UNIT'
[Unit]
Description=Dump the PinePhone's hardware state and run experiments, to the card (factory#251; copied onto the card)
ConditionPathExists=!/var/lib/pinephone-shotgun/disable
After=multi-user.target pinephone-usb-gadget.service phrog.service

[Service]
Type=exec
ExecStart=/usr/bin/bash /var/lib/pinephone-shotgun/pinephone-shotgun
TimeoutStopSec=20

[Install]
WantedBy=graphical.target
UNIT
chmod 0644 "${deploy}/etc/systemd/system/pinephone-shotgun.service"
# usb0 is "unmanaged" in NetworkManager's own udev rules, which left the phone
# without an address; this is the same rule the image now carries.
install -d -m 0755 "${deploy}/etc/udev/rules.d"
install -m 0644 "${here}/phosh/86-pinephone-usb.rules" "${deploy}/etc/udev/rules.d/86-pinephone-usb.rules"
ln -sfn /etc/systemd/system/pinephone-shotgun.service "${deploy}/etc/systemd/system/graphical.target.wants/pinephone-shotgun.service"
for arg in "$@"; do
    for entry in "${root}"/boot/loader/entries/*.conf; do
        if ! grep -q "^options .*[[:space:]]${arg}\([[:space:]]\|\$\)" "${entry}"; then
            sed -i "s|^options .*|& ${arg}|" "${entry}"
            echo "added ${arg} to ${entry##*/}"
        fi
    done
done
sync
echo "installed on ${deploy##*/}"
grep -h '^options' "${root}"/boot/loader/entries/*.conf 2>/dev/null | cut -c1-300 || true
ls -lZ "${var}/lib/pinephone-shotgun/pinephone-shotgun" "${deploy}/etc/systemd/system/pinephone-shotgun.service" "${deploy}/etc/systemd/system/graphical.target.wants/pinephone-shotgun.service"
ls -ldZ "${var}/lib" "${deploy}/etc/systemd/system"
