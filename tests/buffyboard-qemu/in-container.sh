#!/usr/bin/env bash
# Runs inside the throwaway Fedora container started by run.sh.
set -euo pipefail

ref="${BUFFY_REF:-3.6.0}"
test_dir=/repo/tests/buffyboard-qemu
root=/work/root
disk=/work/disk.img

dnf -q -y install --setopt=install_weak_deps=False \
    qemu-system-x86-core e2fsprogs python3 curl dpkg dracut kmod git meson gcc ninja-build \
    pkgconf-pkg-config libinput-devel inih-devel systemd-devel libxkbcommon-devel libdrm-devel \
    >/dev/null

if [[ "${BUFFY_REBUILD:-0}" == 1 || ! -f "${root}/.base-done" ]]; then
    echo "== build buffyboard ${ref}"
    rm -rf /work/buffybox /work/stage "${root}" "${disk}" /work/overlay.sha
    git clone -q --depth 1 --branch "${ref}" --recurse-submodules --shallow-submodules \
        https://gitlab.postmarketos.org/postmarketOS/buffybox.git /work/buffybox
    rm -rf /work/buffybox/_b
    meson setup -Dsystemd=true -Dman=false --prefix=/usr /work/buffybox/_b /work/buffybox
    DESTDIR=/work/stage meson install -C /work/buffybox/_b --quiet
    (cd /work/buffybox && git describe --tags --always) | sed 's/^/built buffybox /'

    echo "== assemble guest root from the image"
    mkdir -p "${root}"
    cp -a /image/. "${root}/"
    cp -a /work/stage/. "${root}/"
    # Libraries buffyboard needs that Monk doesn't ship (packaging input).
    : > /work/missing-libs.txt
    ldd /work/stage/usr/bin/buffyboard | awk '/=>/ {print $3}' | while read -r lib; do
        [[ -n "${lib}" ]] || continue
        if [[ ! -e "${root}${lib}" ]]; then
            echo "${lib}" >> /work/missing-libs.txt
            mkdir -p "${root}$(dirname "${lib}")"
            cp -aL "${lib}" "${root}${lib}"
        fi
    done
    # libinput's own dependencies, if any are missing too
    for lib in $(ldd /usr/lib64/libinput.so.* 2>/dev/null | awk '/=>/ {print $3}'); do
        if [[ ! -e "${root}${lib}" ]]; then
            echo "${lib}" >> /work/missing-libs.txt
            cp -aL "${lib}" "${root}${lib}"
        fi
    done
    cp -a /image/usr/lib/modules/*/vmlinuz /work/vmlinuz

    # Fedora's kernel has CONFIG_FB_DEVICE off, so it has no /dev/fb0 (see
    # docs/buffyboard.md). To test everything else, boot the same root on
    # Debian testing's kernel, which has it on. Its modules go in the guest
    # root and its initramfs is made here with dracut.
    echo "== fetch a kernel with CONFIG_FB_DEVICE (Debian testing)"
    python3 -I "${test_dir}/fetch-debian-kernel.py" > /work/debian-kernel-urls.txt
    rm -rf /work/debk && mkdir -p /work/debk
    while read -r url; do
        curl -fsSL "${url}" -o /work/debk.deb
        dpkg-deb -x /work/debk.deb /work/debk
    done < /work/debian-kernel-urls.txt
    dmods="$(find /work/debk/usr/lib/modules -mindepth 1 -maxdepth 1 -type d | head -1)"
    dver="$(basename "${dmods}")"
    echo "${dver}" > /work/debian-kernel-version.txt
    depmod -b /work/debk/usr "${dver}"
    cp -a "${dmods}" "${root}/usr/lib/modules/${dver}"
    cp "${dmods}/vmlinuz" /work/vmlinuz-debian
    dracut -q --force --no-hostonly --no-hostonly-cmdline -m "base rootfs-block" \
        --kmoddir "${dmods}" --kver "${dver}" \
        --add-drivers "virtio_blk ext4" /work/initrd-debian.img "${dver}"
    touch "${root}/.base-done"
fi

# Files under test and the test-only files go on top of the cached root. The
# disk is made again only when they change.
sum="$( (cd /repo && find system_files/monk tests/buffyboard-qemu/fakedev.py tests/buffyboard-qemu/evwatch.py tests/buffyboard-qemu/guest-shell.service -type f -print0 | sort -z | xargs -0 sha256sum) | sha256sum)"
if [[ ! -f "${disk}" || "$(cat /work/overlay.sha 2>/dev/null)" != "${sum}" ]]; then
    echo "== overlay system_files/monk and test files, make the disk"
    cp -a /repo/system_files/monk/. "${root}/"
    # Test-only files: a root shell on the serial port, a uinput helper.
    install -m 0755 "${test_dir}/fakedev.py" "${root}/usr/local/bin/fakedev"
    install -m 0755 "${test_dir}/evwatch.py" "${root}/usr/local/bin/evwatch"
    mkdir -p "${root}/etc/pinniped-os" "${root}/etc/systemd/system/multi-user.target.wants"
    cp "${test_dir}/guest-shell.service" "${root}/etc/systemd/system/pinniped-test-shell.service"
    ln -sf ../pinniped-test-shell.service \
        "${root}/etc/systemd/system/multi-user.target.wants/pinniped-test-shell.service"
    # The kernel console is on ttyS0 too, so no login prompt there.
    ln -sf /dev/null "${root}/etc/systemd/system/serial-getty@ttyS0.service"
    mkdir -p "${root}/var/roothome"
    echo 'set enable-bracketed-paste off' > "${root}/var/roothome/.inputrc"
    size="$(du -sm "${root}" | cut -f1)"
    rm -f "${disk}"
    truncate -s "$((size * 13 / 10 + 512))M" "${disk}"
    mke2fs -q -t ext4 -d "${root}" -L guest "${disk}"
    echo "${sum}" > /work/overlay.sha
fi

echo "== run the scenarios"
exec python3 -I "${test_dir}/${BUFFY_DRIVE:-drive.py}" /work
