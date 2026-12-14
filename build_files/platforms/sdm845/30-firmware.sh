#!/usr/bin/env bash
# SDM845 overlay: the phone's own firmware (factory#79).
#
# The DSP, modem, GPU zap and Wi-Fi blobs are signed for each phone model and
# aren't redistributable, so the image doesn't carry them. droid-juicer copies
# them from the stock OS's vendor partitions on first boot into /var, which
# survives upgrades and rollbacks, and the kernel finds them through
# /usr/lib/firmware/updates.
set -euo pipefail

dnf -y install droid-juicer
systemctl enable droid-juicer.service pinniped-sdm845-firmware-names.service \
    pinniped-sdm845-remoteproc.service

# droid-juicer reads its per-device config from the package; a stale copy in
# /etc would shadow it.
rm -rf /etc/droid-juicer

rm -rf /usr/lib/firmware/updates
ln -s /var/lib/firmware-extract /usr/lib/firmware/updates
