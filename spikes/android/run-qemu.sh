#!/usr/bin/env bash
# Boots a disk made by install.sh in QEMU with a display, to look at and
# use, where boot-test.sh only checks over the serial console.
#
#   spikes/android/run-qemu.sh disk.raw
#
# The guest gets a virtio GPU that renders on the host's GPU (virgl), a USB
# keyboard and tablet, and a network card. Port 5555 of the guest is the
# host's 127.0.0.1:5555, for adb where the image was built to listen there
# (EXTRA_KARGS=androidboot.steller.adb_tcp_port=5555). The serial console is
# this terminal; Ctrl-a x quits.
#
# Steller needs the virgl device: without a GPU its Mesa falls back to
# rendering in software, and the buffer allocator can't yet make buffers
# for that on a virtio GPU. VIRGL=0 gives a plain virtio GPU, for the
# Cuttlefish payload.
#
#   ARCH=aarch64     an aarch64 image (emulated in full on another host)
#   DISPLAY_KIND     QEMU's display: gtk (default), sdl, or egl-headless
#                    with a VNC server on 127.0.0.1:5900
#   MEMORY           in MiB, 6144 by default
set -euo pipefail

disk="${1:?disk image}"
arch="${ARCH:-$(uname -m)}"
kind="${DISPLAY_KIND:-gtk}"

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

case "${arch}" in
    x86_64)
        qemu=(qemu-system-x86_64 -machine q35)
        code="${OVMF_CODE:-/usr/share/OVMF/OVMF_CODE_4M.fd}"
        vars="${OVMF_VARS:-/usr/share/OVMF/OVMF_VARS_4M.fd}"
        gpu=virtio-vga
        ;;
    aarch64)
        qemu=(qemu-system-aarch64 -machine virt)
        code="${OVMF_CODE:-/usr/share/AAVMF/AAVMF_CODE.fd}"
        vars="${OVMF_VARS:-/usr/share/AAVMF/AAVMF_VARS.fd}"
        gpu=virtio-gpu
        ;;
    *) echo "Unknown architecture ${arch}" >&2; exit 1 ;;
esac
cp "${vars}" "${work}/vars.fd"

# Android for x86_64 needs SSE4.2 and POPCNT, which QEMU's default emulated
# CPU doesn't have.
accel=(-accel tcg,thread=multi -cpu max)
if [ "${arch}" = "$(uname -m)" ] && [ -w /dev/kvm ]; then
    accel=(-accel kvm -cpu host)
fi

if [ "${VIRGL:-1}" = 1 ]; then
    [ "${gpu}" = virtio-vga ] && gpu=virtio-vga-gl || gpu=virtio-gpu-gl-pci
    case "${kind}" in
        egl-headless) display=(-display egl-headless -vnc 127.0.0.1:0) ;;
        *) display=(-display "${kind},gl=on") ;;
    esac
else
    [ "${gpu}" = virtio-vga ] || gpu=virtio-gpu-pci
    case "${kind}" in
        egl-headless) display=(-display none -vnc 127.0.0.1:0) ;;
        *) display=(-display "${kind}") ;;
    esac
fi

exec "${qemu[@]}" "${accel[@]}" -smp "$(nproc)" -m "${MEMORY:-6144}" \
    -drive if=pflash,format=raw,readonly=on,file="${code}" \
    -drive if=pflash,format=raw,file="${work}/vars.fd" \
    -drive if=virtio,format=raw,file="${disk}" \
    -netdev user,id=net0,hostfwd=tcp:127.0.0.1:5555-:5555 -device virtio-net-pci,netdev=net0 \
    -device virtio-rng-pci \
    -vga none -device "${gpu}" "${display[@]}" \
    -device qemu-xhci -device usb-kbd -device usb-tablet \
    -serial mon:stdio
