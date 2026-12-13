#!/usr/bin/env bash
# Measures the RAM floor of an armhf Debian-lane disk (factory#253): boots a
# disk made by tests/debian/vm-install.sh on QEMU's 32-bit arm virt machine
# under U-Boot's EFI at each RAM size in MEMS, and records whether it
# reaches the login prompt, how long that took, and what memory looks like
# once boot has finished.
#
#   ARCH=armhf tests/debian/vm-install.sh localhost/monk:forky out/disk.raw
#   MEMS="1024 512 256" tests/debian/mem-floor.sh out/disk.raw out/mem
#
# The machine is the one boot-test.sh boots for armhf (virt, highmem=off,
# cortex-a15, 2 CPUs, TCG, U-Boot's EFI, virtio disk, user networking); only
# -m changes. TCG is slow, so boot times are much longer than on hardware.
#
# The image has no password to log in with, so the script injects a probe
# through the kernel command line. It copies the disk once (sparse) and adds
# to the systemd-boot entry on the copy's ESP:
#
#   systemd.set_credential_binary=systemd.extra-unit.memprobe.service:...
#   systemd.wants=memprobe.service
#
# systemd's debug generator turns that credential into a small unit that
# runs a shell script from a second, tiny virtio disk (serial "memprobe").
# The script waits for `systemctl is-system-running --wait`, lets the
# system settle for SETTLE seconds, prints free -m, /proc/meminfo, the
# largest processes, systemd-analyze, failed units and df on the serial
# console (each line prefixed "MP "), then powers off. Disks are opened with
# snapshot=on, so the copy is never changed by a boot.
#
# Environment:
#   MEMS           RAM sizes in MiB (default "1024 512 256")
#   EXTRA_KARGS    more kernel arguments for every boot, e.g. "cma=16M"
#   SETTLE         seconds to wait after boot finished (default 60)
#   BOOT_TIMEOUT   seconds to reach the login prompt (default 2400)
#   PROBE_TIMEOUT  seconds from the login prompt to the probe's end
#                  (default 1800, raised by UPGRADE_TIMEOUT with UPGRADE_CMD)
#   UPGRADE_CMD    if set, a command the probe then runs as root under
#                  systemd-run, recording its memory peak, MemAvailable's low
#                  point and the disk space used on /sysroot before, during
#                  and after. For example "bootc upgrade", "bootc switch
#                  ghcr.io/pinniped-os/monk:forky-20261207", or a plain pull
#                  through the image's signature policy: "skopeo copy
#                  --remove-signatures docker://ghcr.io/pinniped-os/monk:forky
#                  oci:/var/tmp/pull:forky". Needs the registry reachable.
#                  A size whose probe doesn't report the command exiting 0
#                  fails, so CI can use it as an update check.
#   UPGRADE_TIMEOUT seconds for that command (default 5400)
#   INSECURE_REGISTRY a registry (host:port) the guest may reach over plain
#                  HTTP, written to a registries.conf.d drop-in before
#                  UPGRADE_CMD runs. The guest reaches the host's 127.0.0.1
#                  as 10.0.2.2, e.g. INSECURE_REGISTRY=10.0.2.2:5000 for a
#                  registry on the host's port 5000.
#   TCG_KARGS      kernel arguments that only make up for TCG's slowness
#                  (default systemd.default_device_timeout_sec=600: with
#                  several TCG guests on one host, udev can take longer than
#                  the 90 s systemd waits for the root device by default)
#   UBOOT_BIN      U-Boot for QEMU's arm virt (default Debian/Ubuntu's
#                  u-boot-qemu path)
#
# Needs qemu-system-arm, u-boot-qemu, mtools, sfdisk (fdisk), jq and base64.
# Writes OUT/mem-<MiB>.log (the serial log), OUT/results.tsv and
# OUT/results.md. Exits non-zero if the largest size in MEMS fails, so CI
# can use it as a check; smaller sizes failing is a result, not an error.
set -euo pipefail

DISK="${1:?disk image from vm-install.sh}"
OUT="${2:?output directory}"
MEMS="${MEMS:-1024 512 256}"
EXTRA_KARGS="${EXTRA_KARGS:-}"
SETTLE="${SETTLE:-60}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-2400}"
UPGRADE_CMD="${UPGRADE_CMD:-}"
TCG_KARGS="${TCG_KARGS-systemd.default_device_timeout_sec=600}"
UPGRADE_TIMEOUT="${UPGRADE_TIMEOUT:-5400}"
INSECURE_REGISTRY="${INSECURE_REGISTRY:-}"
probe_default=1800
[[ -n "${UPGRADE_CMD}" ]] && probe_default=$((1800 + UPGRADE_TIMEOUT))
PROBE_TIMEOUT="${PROBE_TIMEOUT:-${probe_default}}"
UBOOT="${UBOOT_BIN:-/usr/lib/u-boot/qemu_arm/u-boot.bin}"
QEMU="${QEMU:-qemu-system-arm}"
POLL="${POLL:-5}"
export MTOOLS_SKIP_CHECK=1

[[ -s "${UBOOT}" ]] || { echo "::error::No U-Boot for QEMU arm virt at ${UBOOT}"; exit 1; }
[[ "${UPGRADE_CMD}" != *"'"* ]] || { echo "::error::UPGRADE_CMD can't contain single quotes"; exit 1; }
[[ -z "${INSECURE_REGISTRY}" || "${INSECURE_REGISTRY}" =~ ^[A-Za-z0-9.-]+(:[0-9]+)?$ ]] ||
    { echo "::error::INSECURE_REGISTRY must be host or host:port"; exit 1; }
mkdir -p "${OUT}"
work="$(mktemp -d -p "${OUT}" mem-floor.XXXXXX)"
qemu_pid=""
# shellcheck disable=SC2329 # called by the EXIT trap
cleanup() {
    [[ -n "${qemu_pid}" ]] && kill "${qemu_pid}" 2>/dev/null || true
    rm -rf "${work}"
}
trap cleanup EXIT

# --- the probe script, on its own small raw disk ----------------------------
# It runs as root in the booted system. sh reads it line by line from the
# block device, and the final exit stops it before the zero padding.
{
    cat <<EOF
#!/bin/sh
exec >/dev/console 2>&1
systemctl is-system-running --wait >/dev/null 2>&1
echo "MP STATE \$(systemctl is-system-running)"
sleep ${SETTLE}
{
echo BEGIN
cat /proc/uptime | sed 's/^/UPTIME /'
systemd-analyze 2>&1 | head -n 2
free -m
grep -E '^(MemTotal|MemFree|MemAvailable|Buffers|Cached|Shmem|Slab|SReclaimable|SUnreclaim|KernelStack|PageTables|CmaTotal|CmaFree|HighTotal|HighFree|LowTotal|LowFree|Committed_AS|SwapTotal):' /proc/meminfo
echo "PSI \$(head -n 1 /proc/pressure/memory 2>/dev/null)"
ps -eo rss=,comm= --sort=-rss | head -n 12 | sed 's/^/TOP /'
systemctl list-units --failed --no-legend --plain | sed 's/^/FAILED /'
df -m /sysroot /run /tmp /boot /efi 2>/dev/null
du -sm /sysroot/composefs /sysroot/state 2>/dev/null | sed 's/^/DU /'
journalctl --disk-usage
echo END
} 2>&1 | sed 's/^/MP /'
EOF
    if [[ -n "${UPGRADE_CMD}" && -n "${INSECURE_REGISTRY}" ]]; then
        cat <<EOF
mkdir -p /etc/containers/registries.conf.d
printf '[[registry]]\\nlocation = "%s"\\ninsecure = true\\n' '${INSECURE_REGISTRY}' > /etc/containers/registries.conf.d/50-memprobe-insecure.conf
EOF
    fi
    if [[ -n "${UPGRADE_CMD}" ]]; then
        cat <<EOF
{
echo 'UPGRADE-BEGIN ${UPGRADE_CMD}'
bootc status 2>&1 | head -n 20
before=\$(df -m --output=used /sysroot | tail -n 1)
echo "DISK-BEFORE \${before}"
( while :; do
    echo "SAMPLE \$(cut -d' ' -f1 /proc/uptime) used=\$(df -m --output=used /sysroot | tail -n 1 | tr -d ' ') avail=\$(awk '/^MemAvailable:/{print int(\$2/1024)}' /proc/meminfo)"
    sleep 5
  done ) > /run/memprobe-samples &
sampler=\$!
start=\$(cut -d. -f1 /proc/uptime)
timeout ${UPGRADE_TIMEOUT} systemd-run --wait --collect -p MemoryAccounting=yes --unit=memprobe-upgrade ${UPGRADE_CMD}
echo "UPGRADE-RC \$? after \$(( \$(cut -d. -f1 /proc/uptime) - start ))s"
kill \${sampler}
after=\$(df -m --output=used /sysroot | tail -n 1)
echo "DISK-AFTER \${after}"
sort -t= -k2 -n /run/memprobe-samples | tail -n 1 | sed 's/^/PEAK-DISK /'
awk -F'avail=' '{print \$2" "\$0}' /run/memprobe-samples | sort -n | head -n 1 | sed 's/^/LOW-AVAIL /'
journalctl -u memprobe-upgrade --no-pager | tail -n 25
bootc status 2>&1 | head -n 30
echo UPGRADE-END
} 2>&1 | sed 's/^/MP /'
EOF
    fi
    cat <<'EOF'
echo "MP DONE"
systemctl poweroff
exit 0
EOF
} > "${work}/probe.sh"
truncate -s 1M "${work}/probe.sh"

# The unit is small on purpose: 32-bit ARM's kernel command line is 1024
# bytes at most, and the entry already carries the composefs digest twice.
unit='[Service]
Type=exec
ExecStart=/bin/sh -c "until [ -b /dev/disk/by-id/virtio-memprobe ]; do sleep 2; done; exec /bin/sh /dev/disk/by-id/virtio-memprobe"
'
probe_kargs="systemd.set_credential_binary=systemd.extra-unit.memprobe.service:$(printf '%s' "${unit}" | base64 -w0) systemd.wants=memprobe.service"

# --- a copy of the disk with the probe on its boot entries -------------------
echo "Copying ${DISK}"
cp --sparse=always "${DISK}" "${work}/disk.raw"
esp_start="$(sfdisk -J "${work}/disk.raw" | jq -r '.partitiontable.partitions[]
    | select(.type | ascii_upcase == "C12A7328-F81F-11D2-BA4B-00A0C93EC93B") | .start' | head -n 1)"
[[ -n "${esp_start}" ]] || { echo "::error::No ESP on ${DISK}"; sfdisk -l "${DISK}"; exit 1; }
esp="${work}/disk.raw@@$((esp_start * 512))"
mapfile -t entries < <(mdir -b -i "${esp}" ::/loader/entries | grep -i '\.conf$')
((${#entries[@]})) || { echo "::error::No systemd-boot entries on the ESP"; exit 1; }
for entry in "${entries[@]}"; do
    name="${entry##*/}"
    mtype -i "${esp}" "::/loader/entries/${name}" | tr -d '\r' > "${work}/${name}"
    awk -v extra="${probe_kargs} ${TCG_KARGS} ${EXTRA_KARGS}" \
        '/^options[ \t]/ { $0 = $0 " " extra; found = 1 } { print } END { exit !found }' \
        "${work}/${name}" > "${work}/${name}.new"
    mcopy -o -i "${esp}" "${work}/${name}.new" "::/loader/entries/${name}"
    echo "Entry ${name}:"
    sed 's/^/    /' "${work}/${name}.new"
    len="$(awk '/^options[ \t]/ { sub(/^options[ \t]+/, ""); print length }' "${work}/${name}.new")"
    ((len < 1024 - 200)) || echo "::warning::options are ${len} bytes; arm's command line limit is 1024 with initrd= added"
done

# --- boot at each size --------------------------------------------------------
oom='invoked oom-killer|Out of memory|page allocation failure'
os_dead='Initramfs unpacking failed|Kernel panic|Entering emergency mode|You are in emergency mode|Failed to start bootc-root-setup'
firmware_dead='EFI stub: ERROR|No more bootdevs|ERROR: Failed to allocate|efi_load_image.*failed|Synchronous Abort'

printf 'mem_mib\tresult\tlogin_s\tprobe_s\tkernel_memory\tmem_total\tmem_used\tmem_available\tcma_total\tfirst_failure\n' > "${OUT}/results.tsv"

first() { grep -a -m 1 -E "$1" "$2" | sed 's/\r//; s/\x1b\[[0-9;]*m//g' | cut -c1-200 || true; }
mp() { sed 's/\r//' "$2" | grep -a "^MP $1" | head -n 1 | cut -d' ' -f3- || true; }

largest="$(tr ' ' '\n' <<< "${MEMS}" | sort -n | tail -n 1)"
rc=0
for mem in ${MEMS}; do
    log="${OUT}/mem-${mem}.log"
    : > "${log}"
    echo "::group::Booting with ${mem} MiB"
    start=${SECONDS}
    "${QEMU}" \
        -machine virt,highmem=off -cpu cortex-a15 -smp 2 -m "${mem}" \
        -bios "${UBOOT}" \
        -drive if=none,id=hd0,format=raw,snapshot=on,file="${work}/disk.raw" \
        -device virtio-blk-device,drive=hd0 \
        -drive if=none,id=probe,format=raw,readonly=on,file="${work}/probe.sh" \
        -device virtio-blk-device,drive=probe,serial=memprobe \
        -netdev user,id=net0 -device virtio-net-device,netdev=net0 \
        -device virtio-rng-device \
        -display none -serial "file:${log}" -monitor none \
        -no-reboot &
    qemu_pid=$!

    result="" login_s="" probe_s="" failure=""
    deadline=$((SECONDS + BOOT_TIMEOUT))
    while :; do
        sleep "${POLL}"
        if [[ -z "${login_s}" ]] && grep -a -q 'pinniped login:' "${log}"; then
            login_s=$((SECONDS - start))
            deadline=$((SECONDS + PROBE_TIMEOUT))
        fi
        if grep -a -q '^MP DONE' "${log}"; then
            probe_s=$((SECONDS - start)); result=pass; break
        fi
        if grep -a -q -E "${oom}|${os_dead}" "${log}" && [[ -z "${login_s}" ]]; then
            sleep 10; result=fail; break
        fi
        if grep -a -q -E "${firmware_dead}" "${log}"; then
            sleep 2; result=fail; break
        fi
        if ! kill -0 "${qemu_pid}" 2>/dev/null; then
            result=fail; failure="QEMU exited"; break
        fi
        if ((SECONDS > deadline)); then
            result=fail
            failure="timeout ($([[ -n "${login_s}" ]] && echo "no probe output" || echo "no login prompt") after ${BOOT_TIMEOUT}s)"
            break
        fi
    done
    sleep 5
    kill "${qemu_pid}" 2>/dev/null || true
    wait "${qemu_pid}" 2>/dev/null || true
    qemu_pid=""

    # A login prompt alone isn't a pass: the same checks as boot-test.sh,
    # plus the probe's own arguments on the kernel command line.
    if [[ "${result}" == pass ]]; then
        for check in 'efi: EFI v[0-9.]+ by Das U-Boot' 'Kernel command line:.*composefs\.digest=.*systemd\.wants=memprobe' \
            'Finished .*bootc-root-setup' 'pinniped login:' 'Pinniped OS Monk' 'Linux version [^ ]*armmp'; do
            grep -a -q -E "${check}" "${log}" || { result=fail; failure="missing: ${check}"; break; }
        done
    fi
    # With UPGRADE_CMD, the command has to have exited 0 too.
    if [[ "${result}" == pass && -n "${UPGRADE_CMD}" ]] && ! grep -a -q '^MP UPGRADE-RC 0 ' "${log}"; then
        result=fail
        failure="UPGRADE_CMD failed: $(mp 'UPGRADE-RC' "${log}")"
    fi
    # The first OOM, panic or failed unit is worth knowing even on a pass.
    oom_line="$(first "${oom}" "${log}")"
    [[ -z "${failure}" ]] && failure="$(first "${oom}|${os_dead}|${firmware_dead}" "${log}")"
    [[ -z "${failure}" ]] && failure="$(first 'Failed to start' "${log}")"
    [[ -n "${oom_line}" && "${failure}" != "${oom_line}" ]] && failure="${failure}; OOM: ${oom_line}"

    kmem="$(first 'Memory: [0-9]+K/[0-9]+K available' "${log}" | grep -o -E '[0-9]+K/[0-9]+K available' || true)"
    free_line="$(mp 'Mem:' "${log}")"
    total="$(awk '{print $1}' <<< "${free_line}")"
    used="$(awk '{print $2}' <<< "${free_line}")"
    avail="$(awk '{print $6}' <<< "${free_line}")"
    cma="$(mp 'CmaTotal:' "${log}" | awk '{print int($1/1024)}')"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "${mem}" "${result}" "${login_s:--}" "${probe_s:--}" \
        "${kmem:--}" "${total:--}" "${used:--}" "${avail:--}" "${cma:--}" "${failure:--}" >> "${OUT}/results.tsv"

    echo "${mem} MiB: ${result}, login prompt after ${login_s:-never}s${failure:+ (${failure})}"
    sed 's/\r//' "${log}" | grep -a '^MP ' || true
    echo "::endgroup::"
    if [[ "${result}" != pass && "${mem}" == "${largest}" ]]; then
        echo "::error::The largest size, ${mem} MiB, didn't pass"
        rc=1
    fi
done

{
    echo "Kernel arguments added: \`${EXTRA_KARGS:-none}\`, plus \`${TCG_KARGS:-none}\` for TCG and the probe's"
    echo
    echo "| RAM (MiB) | Result | Login prompt (s, TCG) | Kernel \`Memory:\` | MemTotal | Used | Available | CMA | First failure |"
    echo "|---|---|---|---|---|---|---|---|---|"
    tail -n +2 "${OUT}/results.tsv" | while IFS=$'\t' read -r m r l _ k t u a c f; do
        echo "| ${m} | ${r} | ${l} | ${k} | ${t} | ${u} | ${a} | ${c} | ${f//|/\\|} |"
    done
} > "${OUT}/results.md"
cat "${OUT}/results.md"
exit "${rc}"
