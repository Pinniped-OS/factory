# Test image for the armhf Qualcomm kernel's QEMU gate (factory#256). Not
# published. It takes the published, signed monk:forky (armhf) and swaps
# Debian's armmp kernel for the one build.sh made, so the Debian lane's own
# install and boot test (tests/debian/vm-install.sh, boot-test.sh) runs on
# QEMU virt with this kernel and nothing else changed.
#
#   docker buildx build --platform linux/arm/v7 -f kernel/armhf-qcom/gate.Containerfile \
#       --build-arg BASE=ghcr.io/pinniped-os/monk@sha256:... \
#       --build-context debs=out/armhf-qcom/debs -t localhost/monk:forky-qcom .
#
# The real device overlay (factory#259) is separate work.

ARG BASE=ghcr.io/pinniped-os/monk:forky@sha256:c2362fd2fc267ddb782bdd196e286beb58992f8d6339c4ded74f397930ff635a
FROM ${BASE}

RUN --mount=type=bind,source=kernel/armhf-qcom/gate-install.sh,target=/gate-install.sh \
    --mount=type=bind,from=debs,source=/,target=/debs \
    --mount=type=tmpfs,dst=/tmp \
    --mount=type=tmpfs,dst=/boot \
    bash /gate-install.sh

RUN bootc container lint
