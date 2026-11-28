# Pinniped OS image factory.
#
# One Containerfile builds every image. IMAGE_NAME picks which one:
# build_files/shared/ runs for all images, then build_files/<IMAGE_NAME>/,
# then, for a platform overlay, build_files/platforms/<IMAGE_PLATFORM>/.
#
#   podman build --build-arg IMAGE_NAME=harbor -t localhost/harbor:45 .
#   podman build --build-arg IMAGE_NAME=monk --build-arg IMAGE_PLATFORM=droidc \
#       -t localhost/monk:45-droidc .

ARG BASE_IMAGE=quay.io/fedora/fedora-bootc
ARG RELEASE=45

# Build scripts and files, mounted into the build stage so they never
# end up as a layer in the image.
FROM scratch AS ctx
COPY build_files /build_files
COPY system_files /system_files
COPY keys /keys

FROM ${BASE_IMAGE}:${RELEASE}

ARG IMAGE_NAME
ARG IMAGE_PLATFORM=""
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
