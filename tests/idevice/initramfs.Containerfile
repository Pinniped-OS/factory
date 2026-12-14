# factory#298: a bootc image with the -idevice dracut drop-in and its
# initramfs regenerated. Built only by .github/workflows/idevice-bootc-none.yml,
# to measure the m1n1 blob; never pushed. The context needs only
# system_files/platforms/idevice/ (the repository root works too):
#
#   podman build -f tests/idevice/initramfs.Containerfile \
#       --build-arg BASE_IMAGE=quay.io/fedora/fedora-bootc:45 .

ARG BASE_IMAGE=quay.io/fedora/fedora-bootc:45
FROM ${BASE_IMAGE}

COPY system_files/platforms/idevice/usr/lib/dracut/dracut.conf.d/ /usr/lib/dracut/dracut.conf.d/

# The regeneration command from Fedora's bootc docs ("The initial RAM disk",
# gitlab.com/fedora/bootc/docs, modules/ROOT/pages/initramfs.adoc).
RUN set -xe; kver=$(ls /usr/lib/modules); env DRACUT_NO_XATTR=1 dracut -vf /usr/lib/modules/$kver/initramfs.img "$kver"

RUN bootc container lint
