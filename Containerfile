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
# and flattens it so Selkie doesn't download them. CI then splits either
# into layers by package (.github/scripts/rechunk.sh).

ARG BASE_IMAGE=quay.io/fedora/fedora-bootc
ARG RELEASE=46@sha256:0ab08cbc039a073a4028f76ace5b5a61d100654603bc6f7626937add6975b037
# "@sha256:..." to pin the base, or empty to follow the tag. CI passes the
# digest from images.toml, with BASE_IMAGE set to its ghcr.io mirror.
ARG BASE_DIGEST=
ARG DROIDC_SESSION_COMPAT=none
# Pinniped OS's own RPMs: what Pinniped-OS/packages builds because Fedora
# doesn't ship it, published as an image that holds only a dnf repository in
# /repo (docs/packages.md). Pinned by digest; Renovate moves it.
ARG PINNIPED_PACKAGES=ghcr.io/pinniped-os/packages:f45@sha256:e1c699a0035bd658e7ae59f667e3a036f2f39cc45435448c77521642731856d1
# "repo" for an image with packages = true in images.toml, which installs
# from that repository; "none" for every other image, whose build then never
# pulls it.
ARG PINNIPED_PACKAGES_USE=none

# Keep the shared inputs independent of variant, overlay, and release
# metadata. Both the native CI builds and local builds can reuse this stage.
FROM scratch AS shared-context
COPY build_files/build.sh /build_files/build.sh
COPY build_files/shared/ /build_files/shared/
COPY system_files/shared/ /system_files/shared/

# The repository the variant and overlay steps mount at
# /var/cache/pinniped-packages, for build_files/pinniped-packages.sh. Only the
# packages a variant installs from it end up in an image. BuildKit builds the
# one stage PINNIPED_PACKAGES_USE names and skips the other.
FROM scratch AS pinniped-packages-none
WORKDIR /repo
FROM ${PINNIPED_PACKAGES} AS pinniped-packages-repo
FROM pinniped-packages-${PINNIPED_PACKAGES_USE} AS pinniped-packages

FROM ${BASE_IMAGE}:${RELEASE}${BASE_DIGEST} AS fedora-shared
# Set to a new value when live repositories should be resolved again.
ARG FEDORA_PACKAGE_REFRESH=""
RUN --mount=type=bind,from=shared-context,source=/,target=/ctx \
    --mount=type=cache,dst=/var/cache/libdnf5 \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build_files/build.sh shared

# The remaining build scripts and files are mounted, so they never end up
# as a layer in the image.
FROM scratch AS ctx
COPY build_files /build_files
COPY system_files /system_files
COPY keys /keys

FROM fedora-shared AS fedora-variant
ARG IMAGE_NAME
ARG RELEASE
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=bind,from=pinniped-packages,source=/repo,target=/var/cache/pinniped-packages \
    --mount=type=cache,dst=/var/cache/libdnf5 \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build_files/build.sh variant

# Fedora packages a variant needs a fix in before Fedora has it, rebuilt here
# (build_files/<IMAGE_NAME>/<package>/build.sh) so that no build tools reach
# the image. Empty for a variant with none.
FROM fedora-variant AS variant-packages
ARG IMAGE_NAME
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/var/cache/libdnf5 \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build_files/build.sh packages

FROM fedora-variant AS bootc
ARG IMAGE_NAME
ARG RELEASE
ARG IMAGE_PLATFORM=""
ARG DROIDC_SESSION_COMPAT
# SDM845 images only: copr or fedora, and an optional board whose DTB the
# deployment boots with (build_files/platforms/sdm845/10-kernel.sh).
ARG SDM845_KERNEL=copr
ARG SDM845_DEVICETREE=""
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=bind,from=pinniped-packages,source=/repo,target=/var/cache/pinniped-packages \
    --mount=type=bind,from=variant-packages,source=/out,target=/var/cache/pinniped-rebuilt \
    --mount=type=cache,dst=/var/cache/libdnf5 \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build_files/build.sh overlay

# Version and branding vary without changing the installed packages.
ARG IMAGE_BASE=fedora
ARG IMAGE_VENDOR=pinniped-os
ARG IMAGE_PRETTY_NAME
ARG IMAGE_REF=""
ARG IMAGE_VERSION=""
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/var/cache/libdnf5 \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build_files/build.sh finalize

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
