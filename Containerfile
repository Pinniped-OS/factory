# Pinniped OS image factory.
#
# One Containerfile builds every image. IMAGE_NAME picks which one:
# build_files/shared/ runs for all images, then build_files/<IMAGE_NAME>/,
# then, for a platform overlay, build_files/platforms/<IMAGE_PLATFORM>/.
#
#   podman build --build-arg IMAGE_NAME=harbor -t localhost/harbor:45 .
#   podman build --build-arg IMAGE_NAME=monk --build-arg IMAGE_PLATFORM=droidc \
#       --target droidc -t localhost/monk:45-droidc .
#
# The bootc target is the bootable image. The droidc target takes the
# linted bootc image, strips the kernel and firmware droidc never uses,
# and flattens it into one layer so Selkie doesn't download them.

ARG BASE_IMAGE=quay.io/fedora/fedora-bootc
ARG RELEASE=45
# "@sha256:..." to pin the base, or empty to follow the tag. CI passes the
# digest from images.toml, with BASE_IMAGE set to its ghcr.io mirror.
ARG BASE_DIGEST=

# Build scripts and files, mounted into the build stage so they never
# end up as a layer in the image.
FROM scratch AS ctx
COPY build_files /build_files
COPY system_files /system_files
COPY keys /keys

FROM ${BASE_IMAGE}:${RELEASE}${BASE_DIGEST} AS bootc

ARG IMAGE_NAME
ARG IMAGE_PLATFORM=""
ARG IMAGE_BASE=fedora
ARG RELEASE
ARG IMAGE_VENDOR=pinniped-os
ARG IMAGE_PRETTY_NAME
ARG IMAGE_REF=""
ARG IMAGE_VERSION=""

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/var/cache/libdnf5 \
    --mount=type=tmpfs,dst=/tmp \
    IMAGE_NAME="${IMAGE_NAME}" \
    IMAGE_PLATFORM="${IMAGE_PLATFORM}" \
    RELEASE="${RELEASE}" \
    IMAGE_VENDOR="${IMAGE_VENDOR}" \
    IMAGE_PRETTY_NAME="${IMAGE_PRETTY_NAME}" \
    IMAGE_REF="${IMAGE_REF}" \
    IMAGE_VERSION="${IMAGE_VERSION}" \
    /ctx/build_files/build.sh

RUN bootc container lint

# -droidc tags: strip what droidc drops at unpack anyway.
FROM bootc AS droidc-strip
ARG IMAGE_NAME
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    IMAGE_NAME="${IMAGE_NAME}" \
    /ctx/build_files/platforms/droidc/strip/boot.sh

# Flatten, so the removed files aren't still in the base layers. This
# drops the base image's config, so set again what it set.
FROM scratch AS droidc
COPY --from=droidc-strip / /
ENV container=oci
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]

# Last, so a build with no --target is the bootable image.
FROM bootc
