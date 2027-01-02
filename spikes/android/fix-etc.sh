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

# What build-linux.sh wants gone from the Android tree.
if [ -f /usr/lib/pinniped/remove.list ]; then
    while read -r f; do
        "${bb}" rm "${f}"
    done < /usr/lib/pinniped/remove.list
fi

[ "$("${bb}" readlink /etc)" = /system/etc ]
"${bb}" rm /etc
"${bb}" mkdir -m 0755 /etc
for f in /system/etc/* /system/etc/.[!.]*; do
    [ -e "${f}" ] || [ -L "${f}" ] || continue
    name="${f##*/}"
    # Android reads its SELinux policy from /system/etc/selinux directly.
    # /etc/selinux is bootc's (below), or absent.
    [ "${name}" = selinux ] && continue
    "${bb}" ln -s "${f}" "/etc/${name}"
done
"${bb}" ls /etc | "${bb}" wc -l

# bootc labels an image from the policy store it finds in the image's
# /etc/selinux: `config` names the policy, and the file contexts and the
# binary policy sit under that name. Android keeps the same things in
# /system/etc/selinux and /vendor/etc/selinux under other names, so lay them
# out the Linux way. At run time Android's /etc is /system/etc and it never
# sees this directory; bootc, in its own mount namespace, does.
if [ "${SELINUX:-off}" != off ]; then
    store=/etc/selinux/android
    "${bb}" mkdir -p "${store}/contexts/files" "${store}/policy"
    "${bb}" printf 'SELINUX=%s\nSELINUXTYPE=android\n' "${SELINUX}" > /etc/selinux/config
    # In the order Android reads them; later entries win.
    for f in /system/etc/selinux/plat_file_contexts /system_ext/etc/selinux/system_ext_file_contexts \
        /product/etc/selinux/product_file_contexts /vendor/etc/selinux/vendor_file_contexts \
        /odm/etc/selinux/odm_file_contexts /usr/lib/pinniped/selinux/file_contexts; do
        [ -f "${f}" ] && "${bb}" cat "${f}"
    done > "${store}/contexts/files/file_contexts"
    "${bb}" cp /usr/lib/pinniped/selinux/policy.30 "${store}/policy/policy.30"
    "${bb}" wc -l "${store}/contexts/files/file_contexts"
fi
