#!/.bb/busybox sh
# Runs in the final image stage under a BusyBox bound in from the Linux stage
# (the Android root has no shell that works at build time: bionic's linker
# lives in an APEX that only exists once Android has booted).
#
# Android's /etc is a symlink to /system/etc. bootc's composefs backend needs
# /etc to be a directory: it walks etc/ when it generates the boot image.
# Make it one, holding a link to each entry of /system/etc, so every path
# under /etc still resolves into the read-only system image.
set -eu
bb=/.bb/busybox

[ "$("${bb}" readlink /etc)" = /system/etc ]
"${bb}" rm /etc
"${bb}" mkdir -m 0755 /etc
for f in /system/etc/* /system/etc/.[!.]*; do
    [ -e "${f}" ] || [ -L "${f}" ] || continue
    name="${f##*/}"
    # Android reads its SELinux policy from /system/etc/selinux directly.
    # Left out of /etc so bootc doesn't take it for a Linux policy store.
    [ "${name}" = selinux ] && continue
    "${bb}" ln -s "${f}" "/etc/${name}"
done
"${bb}" ls /etc | "${bb}" wc -l
