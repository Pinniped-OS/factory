# Pinniped OS image factory.
#
# One Containerfile builds every image. IMAGE_NAME picks which one:
# build_files/shared/ runs for all images, then build_files/<IMAGE_NAME>/,
# then, for a platform overlay, build_files/platforms/<IMAGE_PLATFORM>/.
#
#   podman build --build-arg IMAGE_NAME=harbor -t localhost/harbor:45 .
#   podman build --build-arg IMAGE_NAME=monk --build-arg IMAGE_PLATFORM=droidc \
#       --target droidc -t localhost/monk:45-droidc .
#   For Hooded-droidc also pass --build-arg DROIDC_SESSION_COMPAT=phosh.
#   `just build` reads this setting from images.toml.
#
# The bootc target is the bootable image. The droidc target takes the
# linted bootc image, strips the kernel and firmware droidc never uses,
# and flattens it into one layer so Selkie doesn't download them.

ARG BASE_IMAGE=quay.io/fedora/fedora-bootc
ARG RELEASE=45
# "@sha256:..." to pin the base, or empty to follow the tag. CI passes the
# digest from images.toml, with BASE_IMAGE set to its ghcr.io mirror.
ARG BASE_DIGEST=
ARG DROIDC_SESSION_COMPAT=none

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
ARG DROIDC_SESSION_COMPAT
# SDM845 images only: copr or fedora, and an optional board whose DTB the
# deployment boots with (build_files/platforms/sdm845/10-kernel.sh).
ARG SDM845_KERNEL=copr
ARG SDM845_DEVICETREE=""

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
    DROIDC_SESSION_COMPAT="${DROIDC_SESSION_COMPAT}" \
    SDM845_KERNEL="${SDM845_KERNEL}" \
    SDM845_DEVICETREE="${SDM845_DEVICETREE}" \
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
FROM scratch AS droidc-none
COPY --from=droidc-strip / /
ENV container=oci
LABEL containers.bootc=1
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]

FROM droidc-none AS droidc-phosh
# Compatibility with older Selkie releases: drop these once Selkie ships
# droidc with droidc-dev/droidc#127 (desktop-entry session support).
LABEL containers.droidc.session="Phosh:GNOME" \
      containers.droidc.session.renderer="wayland" \
      containers.droidc.session.exec='["env","WLR_BACKENDS=wayland","phosh-session"]'

FROM droidc-${DROIDC_SESSION_COMPAT} AS droidc

# The bootc image's package list, for CI to keep as an artifact and diff
# (--target package-list --output type=local). packages.txt is in
# release_notes.py's format; signers.txt adds each package's signing key.
FROM bootc AS package-list-build
RUN mkdir /package-list && \
    rpm -qa --qf '%{NAME} %{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH}\n' | sort > /package-list/packages.txt && \
    rpm -qa --qf '%{NAME}.%{ARCH} %|RSAHEADER?{%{RSAHEADER:pgpsig}}:{%|DSAHEADER?{%{DSAHEADER:pgpsig}}:{none}|}|\n' \
        | sort > /package-list/signers.txt

FROM scratch AS package-list
COPY --from=package-list-build /package-list/ /

# Last, so a build with no --target is the bootable image.
FROM bootc
