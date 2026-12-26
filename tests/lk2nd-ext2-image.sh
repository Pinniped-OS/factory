#!/usr/bin/env bash
# Drive lk2nd-sync through install, upgrade and rollback on a real ext2
# image, the file system lk2nd reads (factory#257). No loop device and no
# root: the image is mounted with fuse2fs, and every check reads the image
# back with debugfs after it is unmounted and e2fsck has passed.
#
# This is not a boot. lk2nd runs only on Qualcomm hardware, not on QEMU's
# virt machine. What it shows: after each bootc step, the default label in
# /extlinux/extlinux.conf on the image names the right deployment's
# kernel, initramfs and DTB, byte for byte, and the file system is clean.
#
# It runs twice. "boot": bootc's entries are on the ext2 partition, as on
# the ostree backend or with grub. "esp": bootc's composefs backend writes the
# kernel, initramfs and entries to the ESP and leaves the ext2 /boot empty
# (factory#335). The ESP is a plain directory here, a stand-in for the
# vfat mount: nothing in the script depends on the file system type, but
# vfat itself is not exercised (no loop device, no root). lk2nd-sync reads
# it through bls_dir, and the ext2 image must then hold only what the script
# writes: /extlinux and /lk2nd.
#
# The BLS entries follow bootc's composefs backend (see the fixture notes
# in tests/test_lk2nd_sync.py). The deployments' own trees, where the
# script finds each DTB, are plain directories here. As on a device, only
# the booted one is visible, except at "upgrade finalized": that step
# also passes deployment_root, standing in for the mount of the new
# deployment that nothing provides yet (#259).
#
# Needs: python3, mke2fs, e2fsck, debugfs, fuse2fs, fusermount3 or
# fusermount, and /dev/fuse. CI runs it in a Fedora container.
#
# Usage: tests/lk2nd-ext2-image.sh [workdir]

set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
script="${here}/../system_files/platforms/apq8064/usr/libexec/pinniped-os/lk2nd-sync"
base=${1:-$(mktemp -d "${TMPDIR:-/tmp}/lk2nd-ext2.XXXXXX")}
work=${base}
img="${work}/boot.img"
mnt="${work}/mnt"
# Where bootc's entries, kernels and initramfs are: ${mnt} or ${work}/esp.
bls=${mnt}
# What the paths in an entry start with: /boot, or nothing on an ESP.
entry_root=/boot
dtb=qcom-apq8064-asus-nexus7-flo.dtb
A=$(printf 'a%.0s' {1..128})
B=$(printf 'b%.0s' {1..128})

cleanup() {
    if mountpoint -q "${mnt}" 2>/dev/null; then unmount; fi
}
trap cleanup EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

unmount() {
    if command -v fusermount3 >/dev/null; then
        fusermount3 -u "${mnt}"
    elif command -v fusermount >/dev/null; then
        fusermount -u "${mnt}"
    else
        umount "${mnt}"
    fi
    # fuse2fs flushes and closes the image as it exits.
    for _ in $(seq 50); do
        mountpoint -q "${mnt}" || return 0
        sleep 0.1
    done
    fail "${mnt} is still mounted"
}

mount_image() {
    fuse2fs -o fakeroot "${img}" "${mnt}"
}

# The kernel version a deployment ships, by digest.
kver() {
    case "$1" in
        "$A") echo 7.3.6-1-armmp ;;
        "$B") echo 7.3.7-1-armmp ;;
    esac
}

# bootc's copy of a deployment's kernel and initrd on /boot, and the
# deployment's own tree with the same kernel and its DTB. Sizes are a few
# MiB so the copy is not trivial.
deployment() {
    local digest=$1 tree k
    k=$(kver "${digest}")
    mkdir -p "${bls}/bootc_composefs-${digest}"
    # A fixed first block: random bytes start with gzip's magic once in
    # 65536 files, and lk2nd-sync then reads the kernel as a gzip one.
    { head -c 4096 /dev/zero; head -c 3141632 /dev/urandom; } > "${work}/vmlinuz-${k}"
    head -c 5242880 /dev/urandom > "${work}/initrd-${k}"
    cp "${work}/vmlinuz-${k}" "${bls}/bootc_composefs-${digest}/vmlinuz"
    cp "${work}/initrd-${k}" "${bls}/bootc_composefs-${digest}/initrd"
    tree="${work}/deploy/${digest}/usr/lib/modules/${k}"
    mkdir -p "${tree}/dtb/qcom"
    cp "${work}/vmlinuz-${k}" "${tree}/vmlinuz"
    printf 'dtb for %s\n' "${k}" > "${tree}/dtb/qcom/${dtb}"
}

# A type 1 entry as bootc's composefs backend writes it.
entry() {
    local digest=$1 sort_key=$2
    printf 'title Pinniped OS Monk %s\nversion %s\n' "${digest:0:2}" "${digest:0:2}"
    printf 'linux %s/bootc_composefs-%s/vmlinuz\n' "${entry_root}" "${digest}"
    printf 'initrd %s/bootc_composefs-%s/initrd\n' "${entry_root}" "${digest}"
    printf 'options root=UUID=0000-fixture rw composefs.digest=v1-sha512-12:%s\n' "${digest}"
    printf 'sort-key %s\n' "${sort_key}"
}

# Write a loader entries directory: primary first, then the secondary.
entries() {
    local dir=$1 primary=$2 secondary=${3:-}
    rm -rf "${dir}"
    mkdir -p "${dir}"
    entry "${primary}" bootc-debian-0 > "${dir}/bootc_debian-${primary:0:2}-1.conf"
    if [[ -n "${secondary}" ]]; then
        entry "${secondary}" bootc-debian-1 > "${dir}/bootc_debian-${secondary:0:2}-0.conf"
    fi
}

# What bootc does last in upgrade finalize and rollback (rollback.rs,
# rename_exchange_bls_entries): swap entries.staged with entries, then
# remove entries.staged.
swap_in_staged() {
    local loader="${bls}/loader"
    if ! mv -T --exchange "${loader}/entries.staged" "${loader}/entries" 2>/dev/null; then
        # fuse2fs or an older mv without RENAME_EXCHANGE: same end state.
        echo "note: no RENAME_EXCHANGE here, swapping the entries with three renames"
        mv -T "${loader}/entries" "${loader}/entries.old"
        mv -T "${loader}/entries.staged" "${loader}/entries"
        mv -T "${loader}/entries.old" "${loader}/entries.staged"
    fi
    rm -rf "${loader}/entries.staged"
}

# run_sync <booted digest> [deployment_root]
run_sync() {
    local booted=$1 others=${2:-}
    printf 'root=UUID=0000-fixture rw composefs.digest=v1-sha512-12:%s\n' \
        "${booted}" > "${work}/cmdline"
    cat > "${work}/lk2nd-sync.conf" <<EOF
[lk2nd-sync]
bls_dir = ${bls}
extlinux_dir = ${mnt}
cmdline = ${work}/cmdline
booted_root = ${work}/deploy/${booted}
deployment_root = ${others}
dtb = ${dtb}
window = 0x07c00000
lock = ${work}/lk2nd-sync.lock
staged_marker = ${work}/no-staged-marker
EOF
    python3 -I "${script}" --config "${work}/lk2nd-sync.conf"
}

# Unmount, check the file system, then read what lk2nd would boot from the
# image itself and compare it with the deployment it should be.
check() {
    local step=$1 want=$2 rollback=${3:-}
    local conf k label linux initrd fdt append second
    unmount
    e2fsck -fn "${img}" >/dev/null 2>&1 || {
        e2fsck -fn "${img}" || true
        fail "${step}: e2fsck found errors"
    }
    conf=$(debugfs -R 'cat /extlinux/extlinux.conf' "${img}" 2>/dev/null)
    [[ -n "${conf}" ]] || fail "${step}: no /extlinux/extlinux.conf on the image"

    # lk2nd boots the label named by "default" (parse_conf in extlinux.c).
    label=$(awk '$1 == "default" { print $2; exit }' <<< "${conf}")
    field() {
        awk -v label="${label}" -v key="$1" '
            $1 == "label" { inside = ($2 == label); next }
            inside && $1 == key { sub(/^[ \t]*[^ \t]+[ \t]+/, ""); print; exit }
        ' <<< "${conf}"
    }
    linux=$(field linux)
    initrd=$(field initrd)
    fdt=$(field fdt)
    append=$(field append)
    [[ -n "${linux}" && -n "${initrd}" && -n "${fdt}" ]] ||
        fail "${step}: default label ${label} is incomplete:"$'\n'"${conf}"

    k=$(kver "${want}")
    same() {
        rm -f "${work}/out"
        debugfs -R "dump $1 ${work}/out" "${img}" >/dev/null 2>&1
        [[ -f "${work}/out" ]] || fail "${step}: $1 is not on the image"
        [[ "$(sha256sum < "${work}/out")" == "$(sha256sum < "$2")" ]] ||
            fail "${step}: $1 differs from $2"
    }
    same "${linux}" "${work}/vmlinuz-${k}"
    same "${initrd}" "${work}/initrd-${k}"
    same "${fdt}" "${work}/deploy/${want}/usr/lib/modules/${k}/dtb/qcom/${dtb}"
    [[ "${append}" == *"composefs.digest=v1-sha512-12:${want}"* ]] ||
        fail "${step}: default label boots the wrong deployment: ${append}"

    # The label booted before stays as the second one.
    second=$(awk '$1 == "label" { n++ } n == 2 && $1 == "append" { print; exit }' <<< "${conf}")
    if [[ -n "${rollback}" ]]; then
        [[ "${second}" == *"v1-sha512-12:${rollback}"* ]] ||
            fail "${step}: no rollback label for ${rollback:0:2}"
    fi
    echo "ok: ${step}: default ${label} boots ${want:0:2} (kernel ${k}, fdt ${fdt})${rollback:+, rollback label ${rollback:0:2}}"
    mount_image
}

# scenario boot|esp
scenario() {
    layout=$1
    work="${base}/${layout}"
    img="${work}/boot.img"
    mnt="${work}/mnt"
    bls=${mnt}
    entry_root=/boot
    if [[ "${layout}" == esp ]]; then
        bls="${work}/esp"
        entry_root=
    fi
    echo "=== layout: ${layout} (bootc's entries are in ${bls##*/})"
    mkdir -p "${work}" "${mnt}" "${bls}"
    truncate -s 64M "${img}"
    mke2fs -q -t ext2 -L boot -F "${img}"
    mount_image

    # bootc install: one deployment, A.
    deployment "$A"
    entries "${bls}/loader/entries" "$A"
    run_sync "$A"
    check "install" "$A"

    # bootc upgrade to B: bootc writes loader/entries.staged and leaves
    # loader/entries alone until shutdown. The run the path unit starts here
    # must not change what lk2nd boots.
    deployment "$B"
    entries "${bls}/loader/entries.staged" "$B" "$A"
    run_sync "$A"
    check "upgrade staged, before shutdown" "$A"

    # Shutdown: bootc-finalize-staged swaps the entries, then the sync
    # unit's ExecStop runs.
    swap_in_staged
    run_sync "$A" "${work}/deploy/{id}"
    check "upgrade finalized" "$B" "$A"

    # bootc rollback (booted into B): entries swapped at once; the path unit
    # runs the script. A's tree is not mounted, so A's DTB comes from the set
    # kept for it.
    entries "${bls}/loader/entries.staged" "$A" "$B"
    swap_in_staged
    run_sync "$B"
    check "rollback" "$A" "$B"

    # Running again changes nothing.
    unmount
    before=$(debugfs -R 'cat /extlinux/extlinux.conf' "${img}" 2>/dev/null)
    mount_image
    run_sync "$B"
    unmount
    [[ "$(debugfs -R 'cat /extlinux/extlinux.conf' "${img}" 2>/dev/null)" == "${before}" ]] ||
        fail "a second run changed extlinux.conf"
    e2fsck -fn "${img}" >/dev/null 2>&1 || fail "e2fsck after the second run"
    echo "ok: second run left extlinux.conf alone"

    # On the ESP layout the ext2 partition holds only what the script wrote:
    # no loader, no bootc_composefs-* directories.
    if [[ "${layout}" == esp ]]; then
        top=$(debugfs -R 'ls -p /' "${img}" 2>/dev/null | awk -F/ 'NF > 5 && $6 !~ /^\.\.?$/ { print $6 }' | sort | tr '\n' ' ')
        [[ "${top}" == "extlinux lk2nd lost+found " ]] ||
            fail "the ext2 partition holds more than the script wrote: ${top}"
        echo "ok: the ext2 partition holds only: ${top}"
    fi
    echo "--- final /extlinux/extlinux.conf:"
    debugfs -R 'cat /extlinux/extlinux.conf' "${img}" 2>/dev/null
}

scenario boot
scenario esp
