#!/usr/bin/env bash
# SDM845 overlay: the Qualcomm phone userspace Nura's device packages pull in
# (device-oneplus-enchilada, soc-qcom, soc-qcom-modem), as Fedora and
# Pocketblue's Copr package it. Packaging the Copr half ourselves is packages#10.
set -euo pipefail

# Fedora: the QRTR bus, remote storage and file servers the modem and DSPs ask
# for, slot handling for ABL, NFC userspace and diagnostic tools, and the
# generic Adreno and WCN3990 firmware.
dnf -y install \
    qrtr \
    rmtfs \
    tqftpserv \
    pd-mapper \
    qbootctl \
    neard \
    neard-tools \
    qcom-firmware \
    atheros-firmware

# Pocketblue's Copr: sensors on the SLPI DSP, MAC addresses from the boot
# arguments, voice calls, SIM slot selection, clean Wi-Fi shutdown and the
# SDM845 ALSA UCM profiles.
dnf -y install \
    hexagonrpc \
    libssc \
    bootmac \
    q6voiced \
    msm-modem-uim-selection \
    ath10k-shutdown \
    alsa-ucm-mobility-sdm845 \
    alsa-utils

# Fedora's sensor proxy has no SSC support. Replace it even if the image
# already installed it, and select the Mobility SIG build explicitly.
sensor_repo='copr:copr.fedorainfracloud.org:group_mobility:common'
if rpm -q iio-sensor-proxy >/dev/null; then
    dnf -y swap --from-repo="${sensor_repo}" iio-sensor-proxy iio-sensor-proxy
else
    dnf -y install --from-repo="${sensor_repo}" iio-sensor-proxy
fi

systemctl enable \
    rmtfs.service \
    tqftpserv.service \
    qbootctl.service \
    hexagonrpcd-sdsp.service \
    bootmac-bluetooth.service

# The SIM slot selection runs before ModemManager. Its [Install] section
# says RequiredBy=ModemManager.service, so `systemctl enable` would stop
# ModemManager from starting whenever there is no SIM. ModemManager wants it
# instead, through system_files/.../ModemManager.service.d.
systemctl enable msm-modem-uim-selection.service
rm -f /etc/systemd/system/ModemManager.service.requires/msm-modem-uim-selection.service
rmdir --ignore-fail-on-non-empty /etc/systemd/system/ModemManager.service.requires 2>/dev/null || true

# The sensor DSP's files come from the phone, where droid-juicer puts them
# (30-firmware.sh). hexagonrpcd-sdsp serves them with -R, set in
# system_files/.../hexagonrpcd-sdsp.service.d.

# Voice calls on the OnePlus 6: the ALSA card and PCM device q6voiced routes
# calls through. The 6T and Poco F1 need their own values, still unchecked.
mkdir -p /etc/q6voiced
printf 'q6voice_card=0\nq6voice_device=6\n' > /etc/q6voiced/oneplus,enchilada.conf
systemctl enable "q6voiced@$(systemd-escape oneplus,enchilada).service"

# The UCM profiles set the mixer; a saved ALSA state from another boot would
# fight them.
systemctl mask alsa-state.service alsa-restore.service

# The RTC can't be set, so keep the clock as an offset from it in /var.
systemctl enable pinniped-sdm845-clock.service pinniped-sdm845-clock-save.timer
