#!/usr/bin/env bash
# Install an image from root's Podman storage and test it on an x86_64 VM.
# Usage: tests/vm/boot.sh localhost/monk:45 ghcr.io/pinniped-os/monk:45
# VM_WORK holds the logs; the disk and SSH keys are removed on exit.
set -euo pipefail

image="${1:?local image in root container storage}"
target="${2:?image reference expected in bootc status}"
logs="${VM_WORK:-${PWD}/vm-logs}"
mkdir -p "${logs}"
logs="$(cd "${logs}" && pwd)"
: > "${logs}/serial.log"
: > "${logs}/install.log"
work="$(mktemp -d)"
qemu=""
ssh_ready=0

cleanup() {
    if [[ -n "${qemu}" ]]; then
        kill "${qemu}" 2>/dev/null || true
        wait "${qemu}" 2>/dev/null || true
    fi
    sudo rm -rf "${work}"
}
diagnose() {
    local rc=$?
    if ((rc != 0)); then
        echo "::error::VM boot test failed (exit ${rc})"
        if ((ssh_ready)); then
            timeout 30 ssh "${ssh_opts[@]}" root@127.0.0.1 \
                'systemctl --failed --no-pager; journalctl -b --no-pager' || true
        fi
        tail -n 120 "${logs}/serial.log" || true
    fi
    cleanup
}
trap diagnose EXIT

ssh-keygen -q -t ed25519 -N '' -f "${work}/key"
truncate -s "${VM_DISK_SIZE:-12G}" "${work}/disk.raw"
sudo podman run --rm --privileged --pid=host \
    --security-opt label=type:unconfined_t \
    -v /dev:/dev -v /var/lib/containers:/var/lib/containers \
    -v "${work}:/output" \
    "${image}" bootc install to-disk \
        --source-imgref "containers-storage:${image}" \
        --target-imgref "${target}" --filesystem ext4 \
        --root-ssh-authorized-keys /output/key.pub \
        --karg console=ttyS0,115200 \
        --via-loopback --generic-image --wipe /output/disk.raw \
    2>&1 | tee "${logs}/install.log"
sudo chown "$(id -u):$(id -g)" "${work}/disk.raw"

code="${OVMF_CODE:-/usr/share/OVMF/OVMF_CODE_4M.fd}"
cp "${OVMF_VARS:-/usr/share/OVMF/OVMF_VARS_4M.fd}" "${work}/vars.fd"
if [[ -w /dev/kvm ]]; then
    accel=(-accel kvm -cpu host)
    boot_timeout="${BOOT_TIMEOUT:-240}"
    echo "Using KVM"
else
    accel=(-accel tcg)
    boot_timeout="${BOOT_TIMEOUT:-900}"
    echo "No usable /dev/kvm; using TCG"
fi
port="${VM_SSH_PORT:-$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')}"
ssh_opts=(-i "${work}/key" -p "${port}" -o BatchMode=yes
    -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
    -o ConnectTimeout=3 -o LogLevel=ERROR)
qemu-system-x86_64 \
    -machine q35 "${accel[@]}" -smp 2 -m 2048 \
    -drive if=pflash,format=raw,readonly=on,file="${code}" \
    -drive if=pflash,format=raw,file="${work}/vars.fd" \
    -drive if=virtio,format=raw,file="${work}/disk.raw" \
    -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:${port}-:22" \
    -device virtio-net-pci,netdev=net0 -device virtio-rng-pci \
    -display none -serial "file:${logs}/serial.log" -monitor none -no-reboot &
qemu=$!

deadline=$((SECONDS + boot_timeout))
while ((SECONDS < deadline)); do
    kill -0 "${qemu}" 2>/dev/null || { echo "QEMU exited before SSH was ready"; exit 1; }
    if ssh "${ssh_opts[@]}" root@127.0.0.1 true 2>/dev/null; then
        ssh_ready=1
        break
    fi
    sleep 3
done
((ssh_ready)) || { echo "SSH did not become ready in ${boot_timeout}s"; exit 1; }

# The image is unconfigured: create the first user with the same one-run key.
ssh "${ssh_opts[@]}" root@127.0.0.1 \
    "useradd -m -u 1000 -p '*' vmtest && install -d -m 700 -o vmtest -g vmtest /var/home/vmtest/.ssh && cat > /var/home/vmtest/.ssh/authorized_keys && chown vmtest:vmtest /var/home/vmtest/.ssh/authorized_keys && chmod 600 /var/home/vmtest/.ssh/authorized_keys && restorecon -RF /var/home/vmtest/.ssh" \
    < "${work}/key.pub"

# The command substitution runs on the guest.
# shellcheck disable=SC2016
timeout "${boot_timeout}" ssh "${ssh_opts[@]}" root@127.0.0.1 \
    'test "$(systemctl is-system-running --wait)" = running' || {
    echo "systemd did not reach running within ${boot_timeout}s"
    exit 1
}
ssh "${ssh_opts[@]}" root@127.0.0.1 'bootc status --format=json' |
    tee "${logs}/status.log" |
    jq -e --arg image "${target}" '.status.booted.image.image.image == $image'
ssh "${ssh_opts[@]}" vmtest@127.0.0.1 \
    "bash -ic 'brew --version && flatpak remotes --columns=name | grep -Fx flathub'"
echo "VM boot and user checks passed"
