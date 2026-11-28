# Pinniped OS image factory.
#
# One Containerfile builds every image. IMAGE_NAME picks which one:
# build_files/shared/ runs for all images, then build_files/<IMAGE_NAME>/.
#
#   podman build --build-arg IMAGE_NAME=harbor -t localhost/harbor:45 .

ARG BASE_IMAGE=quay.io/fedora/fedora-bootc
ARG RELEASE=45

# Build scripts and files, mounted into the build stage so they never
# end up as a layer in the image.
FROM scratch AS ctx
COPY build_files /build_files
COPY system_files /system_files

FROM ${BASE_IMAGE}:${RELEASE}

ARG IMAGE_NAME
ARG RELEASE
ARG IMAGE_VENDOR=pinniped-os
ARG IMAGE_PRETTY_NAME
ARG IMAGE_REF=""
ARG IMAGE_VERSION=""

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/var/cache/libdnf5 \
    --mount=type=tmpfs,dst=/tmp \
    IMAGE_NAME="${IMAGE_NAME}" \
    RELEASE="${RELEASE}" \
    IMAGE_VENDOR="${IMAGE_VENDOR}" \
    IMAGE_PRETTY_NAME="${IMAGE_PRETTY_NAME}" \
    IMAGE_REF="${IMAGE_REF}" \
    IMAGE_VERSION="${IMAGE_VERSION}" \
    /ctx/build_files/build.sh

RUN bootc container lint
