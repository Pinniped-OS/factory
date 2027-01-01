#!/usr/bin/env bash
# Boot gate (#29, #182): install a bootc image to a raw disk, boot it in
# QEMU with UEFI and check it over SSH.
#
#   tests/vm/boot.sh IMAGE TARGET
#
# IMAGE is the image to install, in root's container storage (for example
# localhost/monk:45). TARGET is the reference the installed system tracks
# for updates and must report in `bootc status` (ghcr.io/pinniped-os/monk:45).
#
# The install runs `bootc install to-disk --via-loopback` from the image in a
# privileged root podman container, with a key made for this run as root's
# SSH key. The VM boots with KVM when /dev/kvm is usable and falls back to
# TCG (slow) with longer timeouts. Then, over SSH:
#   - `systemctl is-system-running --wait` must say running;
#   - `bootc status` must show TARGET booted;
#   - for the first user (uid 1000, made over SSH as Anaconda would make it
#     at install), `brew --version` must work and `flatpak remotes` must
#     list Flathub.
#
# With VM_SWITCH_TO set (#184), the boot then goes on to an update and back:
# `bootc switch VM_SWITCH_TO`, reboot, the checks again with VM_SWITCH_TO
# booted, `bootc rollback`, reboot, and the checks again with TARGET booted
# on the digest it started with, and (#235) automatic updates paused, with
# the guard refusing to stage the switched image again, once TARGET ships
# the guard. Each reboot is a clean power-off (so
# ostree finalizes the staged deployment) and a fresh QEMU on the same disk.
# The booted, staged and rollback digests at each step go to digests.md and,
# in GitHub Actions, the job summary. TARGET is then the published image, so
# its first boot's systemd and user checks only warn (a regression already
# shipped mustn't block the change that fixes it); the switched boot must
# pass them, and the rolled-back boot must do as well as the first. The
# image, digest and power-off checks always fail the run.
#
# With VM_DESKTOP set, the VM also gets a display and a keyboard, and the
# first boot goes on to the desktop, as a person would see it: the login
# screen must draw, a password typed there must log the user in, every
# process named in VM_DESKTOP must come up for that user and stay up, and the
# desktop must draw. With VM_FLATPAK, that app is then installed from
# Flathub, opened in the session and closed from the keyboard. The pictures
# (login.png, desktop.png, app.png) are kept in VM_WORK.
#
# Environment:
#   VM_WORK      logs (default ./vm-logs): install.log, serial.log,
#                status.json, and failed.log and journal.log on failure
#   VM_PHASE     all (default), install or boot. install leaves the disk
#                at VM_DISK and the key at VM_KEY; boot boots them. Both
#                must be set for install and boot, so the two halves can
#                run on different machines (an install host without KVM,
#                say). With all they're temporary.
#   VM_DISK_SIZE (12G) VM_CPUS (4) VM_MEMORY (4096, MiB)
#   BOOT_TIMEOUT seconds for SSH, for systemd to settle and for power-off
#                (300 with KVM, 1800 with TCG), per boot
#   VM_SWITCH_TO image reference to switch to after the first boot
#   VM_SWITCH_DIGEST  digest VM_SWITCH_TO must resolve to (optional)
#   VM_INSECURE_REGISTRY  a plain-HTTP registry (host:port) the guest may
#                pull VM_SWITCH_TO from, such as a registry on the runner
#                at 10.0.2.2:5000. Test-only transport config written into
#                the guest; the signature policy is left as shipped.
#   VM_DESKTOP   process names (space-separated) a logged-in user's desktop
#                must run, such as "labwc xfce4-panel xfdesktop"
#   VM_DESKTOP_UNIT  the login screen's unit (display-manager.service)
#   VM_FLATPAK   a Flathub app id to open and close in that session
#   DESKTOP_TIMEOUT  seconds for each step of the desktop checks (180)
#   DESKTOP_SETTLE   seconds the desktop, and then the app, must stay up (20)
#   OVMF_CODE, OVMF_VARS  firmware, found under /usr/share if unset
set -euo pipefail

image="${1:?usage: boot.sh IMAGE TARGET}"
target="${2:?usage: boot.sh IMAGE TARGET}"
phase="${VM_PHASE:-all}"
logs="${VM_WORK:-${PWD}/vm-logs}"
mkdir -p "${logs}"
logs="$(cd "${logs}" && pwd)"
work="$(mktemp -d)"
if ((EUID == 0)); then sudo=(); else sudo=(sudo); fi

case "${phase}" in
    all)
        disk="${work}/disk.raw"
        key="${work}/key"
        ;;
    install | boot)
        disk="${VM_DISK:?VM_PHASE=${phase} needs VM_DISK}"
        key="${VM_KEY:?VM_PHASE=${phase} needs VM_KEY}"
        ;;
    *)
        echo "VM_PHASE must be all, install or boot, not ${phase}" >&2
        exit 2
        ;;
esac

qemu=""
ssh_ready=0
ssh_opts=()
accel=()

# The commands are meant to expand on the guest.
# shellcheck disable=SC2029
guest() {
    ssh "${ssh_opts[@]}" "$@"
}

cleanup() {
    if [[ -n "${qemu}" ]] && kill -0 "${qemu}" 2>/dev/null; then
        kill "${qemu}" 2>/dev/null || true
        wait "${qemu}" 2>/dev/null || true
    fi
    "${sudo[@]}" rm -rf "${work}"
}

diagnose() {
    local rc=$?
    if ((rc != 0)); then
        echo "::error::VM boot test failed (exit ${rc}); logs in ${logs}"
        if ((ssh_ready)); then
            timeout 60 ssh "${ssh_opts[@]}" root@127.0.0.1 \
                'systemctl --failed --no-pager' > "${logs}/failed.log" 2>&1 || true
            timeout 120 ssh "${ssh_opts[@]}" root@127.0.0.1 \
                'journalctl -b --no-pager' > "${logs}/journal.log" 2>&1 || true
            echo "--- systemctl --failed"
            cat "${logs}/failed.log"
            echo "--- journal, warnings and worse (full journal in journal.log)"
            timeout 60 ssh "${ssh_opts[@]}" root@127.0.0.1 \
                'journalctl -b -p warning --no-pager' 2>&1 | tail -n 80 || true
        fi
        if [[ -s "${logs}/serial.log" ]]; then
            echo "--- serial console (last 80 lines)"
            tail -n 80 "${logs}/serial.log"
        fi
    fi
    cleanup
}
trap diagnose EXIT

install_disk() {
    : > "${logs}/install.log"
    mkdir -p "$(dirname "${disk}")" "$(dirname "${key}")"
    rm -f "${key}" "${key}.pub" "${disk}"
    ssh-keygen -q -t ed25519 -N '' -C "vm-boot-$$" -f "${key}"
    truncate -s "${VM_DISK_SIZE:-12G}" "${disk}"
    local start=${SECONDS}
    # The image has no /usr/lib/bootc/install config, so it names no root
    # filesystem: ext4, which every host kernel (GitHub's too) can mount.
    # The fetch check would pull TARGET from the registry; the image under
    # test isn't published yet.
    "${sudo[@]}" podman run --rm --privileged --pid=host \
        --security-opt label=type:unconfined_t \
        -v /dev:/dev -v /var/lib/containers:/var/lib/containers \
        -v "${disk}:/output/disk.raw" -v "${key}.pub:/output/key.pub:ro" \
        "${image}" bootc install to-disk \
        --via-loopback --generic-image --wipe \
        --filesystem ext4 \
        --target-imgref "${target}" --skip-fetch-check \
        --root-ssh-authorized-keys /output/key.pub \
        --karg console=ttyS0,115200 \
        /output/disk.raw 2>&1 | tee -a "${logs}/install.log"
    echo "Installed ${image} to ${disk} in $((SECONDS - start))s"
}

firmware() {
    local code vars pair
    for pair in \
        /usr/share/OVMF/OVMF_CODE_4M.fd:/usr/share/OVMF/OVMF_VARS_4M.fd \
        /usr/share/edk2/ovmf/OVMF_CODE.fd:/usr/share/edk2/ovmf/OVMF_VARS.fd \
        /usr/share/OVMF/OVMF_CODE.fd:/usr/share/OVMF/OVMF_VARS.fd; do
        code="${pair%%:*}"
        vars="${pair#*:}"
        if [[ -r "${code}" && -r "${vars}" ]]; then
            OVMF_CODE="${OVMF_CODE:-${code}}"
            OVMF_VARS="${OVMF_VARS:-${vars}}"
            break
        fi
    done
    if [[ ! -r "${OVMF_CODE:-}" || ! -r "${OVMF_VARS:-}" ]]; then
        echo "No OVMF firmware found; set OVMF_CODE and OVMF_VARS" >&2
        exit 1
    fi
    # The firmware writes its boot entries to the vars file: use a copy.
    cp "${OVMF_VARS}" "${work}/vars.fd"
}

boots=0
timeout=""
port=""
# With soft set, the systemd and user checks warn instead of failing and
# set soft_failed. Image, digest and power-off checks always fail.
soft=""
soft_failed=""
here="$(cd "$(dirname "$0")" && pwd)"
# Asked for a display: the devices a desktop needs, and QMP to see and type.
display=(-display none)
if [[ -n "${VM_DESKTOP:-}" ]]; then
    display+=(-vga none -device "virtio-gpu-pci,xres=1280,yres=800"
        -device virtio-keyboard-pci -device virtio-tablet-pci
        -qmp "unix:${work}/qmp.sock,server=on,wait=off")
fi

fail() {
    if [[ -n "${soft}" ]]; then
        echo "::warning::$*"
        soft_failed=1
        guest root@127.0.0.1 'systemctl --failed --no-pager' 2>&1 || true
        return 0
    fi
    echo "$*" >&2
    exit 1
}

# Starts QEMU on the disk and waits for SSH and for systemd to settle.
# Each boot after the first keeps the previous serial log as
# serial-<boot>.log; serial.log is always the current boot's.
start_vm() {
    local start
    boots=$((boots + 1))
    if ((boots > 1)) && [[ -e "${logs}/serial.log" ]]; then
        mv "${logs}/serial.log" "${logs}/serial-$((boots - 1)).log"
    fi
    : > "${logs}/serial.log"
    ssh_ready=0
    start=${SECONDS}
    qemu-system-x86_64 \
        -machine q35 "${accel[@]}" \
        -smp "${VM_CPUS:-4}" -m "${VM_MEMORY:-4096}" \
        -drive if=pflash,format=raw,unit=0,readonly=on,file="${OVMF_CODE}" \
        -drive if=pflash,format=raw,unit=1,file="${work}/vars.fd" \
        -drive if=virtio,format=raw,cache=unsafe,file="${disk}" \
        -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:${port}-:22" \
        -device virtio-net-pci,netdev=net0 -device virtio-rng-pci \
        "${display[@]}" -monitor none -serial "file:${logs}/serial.log" \
        -no-reboot &
    qemu=$!

    local deadline=$((SECONDS + timeout))
    until guest root@127.0.0.1 true 2>/dev/null; do
        if ! kill -0 "${qemu}" 2>/dev/null; then
            echo "QEMU exited before SSH came up (boot ${boots})" >&2
            exit 1
        fi
        if ((SECONDS >= deadline)); then
            echo "SSH did not come up in ${timeout}s (boot ${boots})" >&2
            exit 1
        fi
        sleep 5
    done
    ssh_ready=1
    echo "Boot ${boots}: SSH up $((SECONDS - start))s after power-on"

    local state
    state="$(timeout "${timeout}" ssh "${ssh_opts[@]}" root@127.0.0.1 \
        'systemctl is-system-running --wait' || true)"
    echo "Boot ${boots}: systemd ${state:-no answer} $((SECONDS - start))s after power-on"
    if [[ "${state}" != running ]]; then
        fail "systemd did not reach running (boot ${boots})"
    fi
}

# Powers the guest off and waits for QEMU to exit. With strict set, a
# power-off that doesn't finish fails the run: a staged deployment is only
# finalized on a clean shutdown.
stop_vm() {
    local strict="${1:-}" deadline
    guest root@127.0.0.1 'systemctl poweroff' || true
    deadline=$((SECONDS + timeout))
    while kill -0 "${qemu}" 2>/dev/null && ((SECONDS < deadline)); do
        sleep 2
    done
    if kill -0 "${qemu}" 2>/dev/null; then
        if [[ -n "${strict}" ]]; then
            echo "The VM did not power off in ${timeout}s (boot ${boots})" >&2
            exit 1
        fi
        echo "::warning::The VM did not power off in ${timeout}s"
        return
    fi
    wait "${qemu}" || true
    qemu=""
    ssh_ready=0
}

# Saves `bootc status` as status-<step>.json (and status.json) and fails
# unless REF is booted. Sets booted_digest.
booted_digest=""
check_booted() {
    local step="$1" ref="$2" file="${logs}/status-$1.json" booted
    guest root@127.0.0.1 'bootc status --format=json' > "${file}"
    cp "${file}" "${logs}/status.json"
    booted="$(entry "${file}" booted image)"
    booted_digest="$(entry "${file}" booted digest)"
    report "${step}" "${file}"
    echo "bootc: booted ${booted:-nothing} ${booted_digest}"
    if [[ "${booted}" != "${ref}" ]]; then
        echo "bootc status shows ${booted:-no booted image}, not ${ref} (${step})" >&2
        exit 1
    fi
    if [[ -z "${booted_digest}" ]]; then
        echo "bootc status shows no digest for the booted image (${step})" >&2
        exit 1
    fi
}

# entry FILE booted|staged|rollback image|digest
entry() {
    local field
    case "$3" in
        image) field='.image.image.image' ;;
        digest) field='.image.imageDigest' ;;
    esac
    jq -r ".status.$2 // {} | ${field} // empty" "$1"
}

# One row per deployment of a step, to digests.md and the job summary.
report() {
    local step="$1" file="$2" slot rows=""
    for slot in booted staged rollback; do
        if [[ -n "$(entry "${file}" "${slot}" image)" ]]; then
            rows+="| ${step} | ${slot} | \`$(entry "${file}" "${slot}" image)\` | \`$(entry "${file}" "${slot}" digest)\` |"$'\n'
        fi
    done
    if [[ ! -s "${logs}/digests.md" ]]; then
        local header
        header="### VM boot: ${target}"$'\n\n'"| Step | Deployment | Image | Digest |"$'\n'"| --- | --- | --- | --- |"$'\n'
        printf '%s' "${header}" > "${logs}/digests.md"
        [[ -z "${GITHUB_STEP_SUMMARY:-}" ]] || printf '%s' "${header}" >> "${GITHUB_STEP_SUMMARY}"
    fi
    printf '%s' "${rows}" >> "${logs}/digests.md"
    [[ -z "${GITHUB_STEP_SUMMARY:-}" ]] || printf '%s' "${rows}" >> "${GITHUB_STEP_SUMMARY}"
}

# The image ships no user: Anaconda makes the first one at install, and
# brew-setup gives Homebrew to uid 1000. Make that user, with the key, once;
# it lives in /etc and /var, so it carries over to the other deployments.
check_user() {
    guest root@127.0.0.1 '{ id vmtest >/dev/null 2>&1 || useradd -m -u 1000 -p "*" vmtest; } &&
        install -d -m 700 -o vmtest -g vmtest ~vmtest/.ssh &&
        install -m 600 -o vmtest -g vmtest /dev/stdin ~vmtest/.ssh/authorized_keys &&
        restorecon -R ~vmtest/.ssh' < "${key}.pub"
    # An interactive shell, as a user would get, so profile.d puts brew on
    # PATH. (Without a terminal bash warns about job control: harmless.)
    local out
    out="$(guest vmtest@127.0.0.1 "bash -ic 'brew --version && flatpak remotes --columns=name'" 2>&1)"
    echo "${out}"
    grep -q '^Homebrew ' <<< "${out}" || fail "brew --version failed for vmtest"
    grep -qx flathub <<< "${out}" || fail "Flathub is not a Flatpak remote for vmtest"
}

# #184: switch to VM_SWITCH_TO, reboot and check; roll back, reboot and
# check that TARGET is back on the digest it started with. The first boot
# (TARGET, already published) ran with soft checks: the switched boot must
# pass them all, and the rolled-back boot must do as well as the first.
switch_and_rollback() {
    local switch_to="${VM_SWITCH_TO}" want="${VM_SWITCH_DIGEST:-}"
    local first_digest="${booted_digest}" first_failed="${soft_failed}"
    local staged staged_digest file
    soft=""
    if [[ -n "${VM_INSECURE_REGISTRY:-}" ]]; then
        # Test-only: lets the guest pull over plain HTTP from the registry
        # on the runner. Transport config, not signature policy.
        guest root@127.0.0.1 "mkdir -p /etc/containers/registries.conf.d &&
            cat > /etc/containers/registries.conf.d/99-vm-boot-test.conf" <<TOML
# Written by tests/vm/boot.sh for the VM boot gate only.
[[registry]]
location = "${VM_INSECURE_REGISTRY}"
insecure = true
TOML
    fi

    echo "Switching to ${switch_to}"
    guest root@127.0.0.1 "bootc switch '${switch_to}'"
    file="${logs}/status-switch.json"
    guest root@127.0.0.1 'bootc status --format=json' > "${file}"
    report switch "${file}"
    staged="$(entry "${file}" staged image)"
    staged_digest="$(entry "${file}" staged digest)"
    if [[ "${staged}" != "${switch_to}" || -z "${staged_digest}" ]]; then
        echo "bootc switch staged ${staged:-nothing}, not ${switch_to}" >&2
        exit 1
    fi
    if [[ -n "${want}" && "${staged_digest}" != "${want}" ]]; then
        echo "bootc switch staged ${staged_digest}, not ${want}" >&2
        exit 1
    fi
    if [[ "${staged_digest}" == "${first_digest}" ]]; then
        echo "::warning::${switch_to} has the same digest as ${target} (${first_digest})"
    fi

    stop_vm strict
    start_vm
    check_booted switched "${switch_to}"
    if [[ "${booted_digest}" != "${staged_digest}" ]]; then
        echo "Booted ${booted_digest} after the switch, not the staged ${staged_digest}" >&2
        exit 1
    fi
    if [[ "$(entry "${logs}/status-switched.json" rollback image)" != "${target}" ]]; then
        echo "${target} is not the rollback deployment after the switch" >&2
        exit 1
    fi
    check_user
    check_guard_record "${staged_digest}" "${first_digest}"

    echo "Rolling back to ${target}"
    guest root@127.0.0.1 'bootc rollback'
    check_guard_queued
    stop_vm strict
    soft="${first_failed}"
    start_vm
    check_booted rolled-back "${target}"
    if [[ "${booted_digest}" != "${first_digest}" ]]; then
        echo "Booted ${booted_digest} after the rollback, not ${first_digest}" >&2
        exit 1
    fi
    check_user
    check_paused "${staged_digest}" "${first_digest}"
}

# #235, on the switched boot, which always has the guard: its boot unit
# recorded what bootc status says is booted (BOOTED) and the rollback
# (ROLLBACK), which the next boot compares with to notice a rollback.
check_guard_record() {
    local booted="$1" rollback="$2" out
    out="$(guest root@127.0.0.1 'cat /var/lib/pinniped-os/last-boot.json' || true)"
    echo "Rollback guard record: ${out:-none}"
    if [[ "$(jq -r '"\(.booted) \(.rollback)"' <<< "${out}" 2>/dev/null)" != "${booted} ${rollback}" ]]; then
        echo "The rollback guard did not record ${booted} booted and ${rollback} as the rollback" >&2
        exit 1
    fi
}

# #235: with the rollback queued and not booted yet, the guard skips the
# automatic update, so a new image can't be staged ahead of the rollback.
check_guard_queued() {
    local out rc=0
    out="$(guest root@127.0.0.1 '/usr/libexec/pinniped-os/update-guard check')" || rc=$?
    echo "${out}"
    if ((rc != 1)) || ! grep -q 'rollback is queued' <<< "${out}"; then
        echo "The guard did not skip the update with a rollback queued (exit ${rc})" >&2
        exit 1
    fi
}

# #235: after the rollback, automatic updates are paused and the guard
# refuses to stage the image rolled back from (FROM). The rolled-back boot
# runs TARGET, the published image, so this only applies once TARGET ships
# the guard. The registry is stood in for, so a publish during the run
# can't change the answer. Rolling back to the same digest (BACK) isn't a
# rollback to the guard, so nothing is paused then.
check_paused() {
    local from="$1" back="$2" guard=/usr/libexec/pinniped-os/update-guard out rc
    if ! guest root@127.0.0.1 "test -x ${guard}"; then
        echo "::notice::${target} has no ${guard} yet; not checking the update pause"
        return
    fi
    if [[ "${from}" == "${back}" ]]; then
        echo "::notice::the new build has the published digest; not checking the update pause"
        return
    fi
    out="$(guest root@127.0.0.1 "cat /var/lib/pinniped-os/updates-paused.json" || true)"
    if [[ "$(jq -r '.from_digest // empty' <<< "${out}" 2>/dev/null)" != "${from}" ]]; then
        echo "Automatic updates are not paused after the rollback from ${from}: ${out:-no marker}" >&2
        exit 1
    fi
    if ! guest root@127.0.0.1 "grep -qF '${from}' /run/motd.d/50-pinniped-updates-paused"; then
        echo "The login message does not say updates are paused" >&2
        exit 1
    fi
    out="$(guest root@127.0.0.1 'systemctl show -P ExecCondition bootc-fetch-apply-updates.service' || true)"
    if ! grep -qF "${guard} check" <<< "${out}"; then
        echo "bootc-fetch-apply-updates.service does not run ${guard} check" >&2
        exit 1
    fi
    rc=0
    out="$(guest root@127.0.0.1 "${guard} check --registry-digest '${from}'")" || rc=$?
    echo "${out}"
    if ((rc != 1)) || ! grep -q 'Automatic updates are paused' <<< "${out}"; then
        echo "The guard did not refuse to stage ${from} (exit ${rc})" >&2
        exit 1
    fi
    echo "Automatic updates are paused after the rollback from ${from}"
}

# wait_for WHAT COMMAND...: retry COMMAND until it works or time is up.
wait_for() {
    local what="$1" end=$((SECONDS + ${DESKTOP_TIMEOUT:-180}))
    shift
    until "$@"; do
        if ((SECONDS >= end)); then
            echo "Desktop: ${what} did not happen in ${DESKTOP_TIMEOUT:-180}s" >&2
            return 1
        fi
        sleep 3
    done
}

qmp() { python3 "${here}/desktop.py" "${work}/qmp.sock" "$@"; }

# More colours than a text console or an empty screen has.
drawn() {
    local shot
    shot="$(qmp shot "${logs}/$1.png")" || return 1
    [[ "${shot##* }" -gt "${2:-16}" ]] && echo "Desktop: $1 screen ${shot% *}, ${shot##* } colours"
}

# The oldest process of that name vmtest has, one per name in VM_DESKTOP, or
# nothing if one is missing. pgrep sees 15 characters of a name.
desktop_pids() {
    guest root@127.0.0.1 "for p in ${VM_DESKTOP}; do pgrep -o -u vmtest -x \"\${p:0:15}\" || exit 1; done" 2>/dev/null
}
desktop_up() { pids="$(desktop_pids)"; }

# A command in vmtest's desktop session, with that session's environment.
in_session() {
    guest root@127.0.0.1 "
        pid=\$(pgrep -o -u vmtest -x '${VM_DESKTOP##* }')
        mapfile -d '' -t env < <(grep -zE '^(WAYLAND_DISPLAY|DISPLAY|DBUS_SESSION_BUS_ADDRESS|XDG_[A-Z_]*|HOME|USER|PATH|LANG)=' /proc/\${pid}/environ)
        cd / && exec runuser -u vmtest -- env -i \"\${env[@]}\" $*"
}
app_running() { in_session flatpak ps --columns=application 2>/dev/null | grep -qx "${VM_FLATPAK}"; }
app_closed() { ! app_running; }

check_desktop() {
    local unit="${VM_DESKTOP_UNIT:-display-manager.service}" pids="" before settle="${DESKTOP_SETTLE:-20}"
    echo "Desktop: checking ${VM_DESKTOP}"
    # The user came after the login screen did: start it again to offer them.
    echo "vmtest:pinniped" | guest root@127.0.0.1 chpasswd
    guest root@127.0.0.1 "systemctl restart '${unit}'"
    wait_for "a login screen" drawn login
    sleep "$((settle / 4))"
    drawn login
    [[ "$(guest root@127.0.0.1 "systemctl is-active '${unit}'")" == active ]] || { echo "${unit} is not active" >&2; exit 1; }
    if desktop_up; then
        echo "The desktop is running before anyone logged in" >&2
        exit 1
    fi

    # The only user is already filled in, and the password has the keyboard.
    qmp type pinniped
    qmp key ret
    if ! wait_for "the session (${VM_DESKTOP})" desktop_up; then
        drawn desktop || true
        echo "--- vmtest's programs"
        guest root@127.0.0.1 'ps -u vmtest -o pid,ppid,stat,comm,args --no-headers | cut -c1-160' || true
        echo "--- vmtest's journal"
        # shellcheck disable=SC2016 # the guest's shell expands it
        guest root@127.0.0.1 'journalctl --no-pager -b -o cat _UID=$(id -u vmtest) | tail -n 80; coredumpctl --no-pager list 2>/dev/null | tail -n 5' || true
        exit 1
    fi
    before="${pids}"
    sleep "${settle}"
    drawn desktop || { echo "The desktop drew nothing" >&2; exit 1; }
    desktop_up || { echo "Part of the desktop is gone ${settle}s after the login" >&2; exit 1; }
    if [[ "${pids}" != "${before}" ]]; then
        echo "Part of the desktop restarted within ${settle}s of the login" >&2
        exit 1
    fi
    guest root@127.0.0.1 'loginctl --no-pager list-sessions'
    echo "Desktop: logged in, and ${VM_DESKTOP} stayed up"
    # A picture of the menu, which opens with this key on these desktops.
    qmp key ctrl-esc
    sleep "$((settle / 5))"
    drawn menu || true
    qmp key esc

    if [[ -n "${VM_FLATPAK:-}" ]]; then
        guest root@127.0.0.1 "flatpak install --system -y --noninteractive flathub '${VM_FLATPAK}'" | tail -n 3
        in_session "systemd-run --user --quiet --collect --setenv=WAYLAND_DISPLAY flatpak run '${VM_FLATPAK}'"
        wait_for "${VM_FLATPAK} starting" app_running
        sleep "${settle}"
        drawn app
        app_running || { echo "${VM_FLATPAK} did not stay open" >&2; exit 1; }
        qmp key alt-f4
        wait_for "${VM_FLATPAK} closing" app_closed
        [[ "$(desktop_pids)" == "${before}" ]] || { echo "The desktop did not survive ${VM_FLATPAK}" >&2; exit 1; }
        echo "Desktop: ${VM_FLATPAK} opened and closed"
    fi
}

boot_and_check() {
    [[ -f "${disk}" && -f "${key}" ]] || { echo "No disk at ${disk} or key at ${key}" >&2; exit 1; }
    firmware
    local start=${SECONDS}
    if [[ -r /dev/kvm && -w /dev/kvm ]]; then
        accel=(-accel kvm -cpu host)
        timeout="${BOOT_TIMEOUT:-300}"
        echo "Booting with KVM"
    else
        accel=(-accel "tcg,thread=multi" -cpu max)
        timeout="${BOOT_TIMEOUT:-1800}"
        echo "::warning::No usable /dev/kvm: booting with TCG, which is slow"
    fi
    port="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
    ssh_opts=(-i "${key}" -p "${port}" -o BatchMode=yes -o IdentitiesOnly=yes
        -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
        -o ConnectTimeout=5 -o ServerAliveInterval=10 -o LogLevel=ERROR)

    # Before a switch, TARGET is the published image: a regression already
    # shipped there warns, so it can't block the change that fixes it.
    [[ -z "${VM_SWITCH_TO:-}" ]] || soft=1
    start_vm
    check_booted installed "${target}"
    check_user
    if [[ -n "${VM_DESKTOP:-}" ]]; then
        check_desktop
    fi
    if [[ -n "${VM_SWITCH_TO:-}" ]]; then
        switch_and_rollback
    fi
    stop_vm
    echo "VM boot checks passed for ${target}${VM_SWITCH_TO:+, through ${VM_SWITCH_TO} and back,} in $((SECONDS - start))s"
}

case "${phase}" in
    all)
        install_disk
        boot_and_check
        ;;
    install) install_disk ;;
    boot) boot_and_check ;;
esac
