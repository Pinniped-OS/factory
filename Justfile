# Local builds with podman. CI does the same thing through docker buildx.
#   just build harbor
#   just build monk 45
#   just build monk 45 droidc     (platform overlay: localhost/monk:45-droidc)

registry := "ghcr.io/pinniped-os"
# The pinned base from images.toml, used when building its release.
pinned_release := `python3 -c 'import tomllib; print(tomllib.load(open("images.toml","rb"))["defaults"]["release"])'`
base_mirror := `python3 -c 'import tomllib; d=tomllib.load(open("images.toml","rb"))["defaults"]; print(d.get("base_mirror") or d["base_image"])'`
base_digest := `python3 -c 'import tomllib; d=tomllib.load(open("images.toml","rb"))["defaults"]; print("@"+d["base_digest"] if d.get("base_digest") else "")'`

default:
    @just --list

# Build one image into local container storage. platform adds an overlay
# from build_files/platforms/ and a tag suffix. For sdm845, sdm845_kernel is
# copr (default) or fedora, and sdm845_devicetree optionally names the board
# whose DTB the deployment boots with (docs/sdm845.md).
build image release="45" platform="" sdm845_kernel="copr" sdm845_devicetree="":
    podman build \
        --build-arg IMAGE_NAME={{image}} \
        --build-arg IMAGE_PLATFORM={{platform}} \
        --build-arg DROIDC_SESSION_COMPAT="$(python3 -c 'import sys, tomllib; images = tomllib.load(open("images.toml", "rb"))["images"]; print(next((v.get("session_compat", "none") for k, v in images.items() if v.get("repo", k) == sys.argv[1] and v.get("platform", "") == sys.argv[2]), "none"))' '{{image}}' '{{platform}}')" \
        --build-arg PINNIPED_PACKAGES_USE="$(python3 -c 'import sys, tomllib; images = tomllib.load(open("images.toml", "rb"))["images"]; print("repo" if any(v.get("packages") for k, v in images.items() if v.get("repo", k) == sys.argv[1]) else "none")' '{{image}}')" \
        --build-arg RELEASE={{release}} \
        --build-arg SDM845_KERNEL={{sdm845_kernel}} \
        --build-arg SDM845_DEVICETREE={{sdm845_devicetree}} \
        --build-arg BASE_DIGEST={{ if release == pinned_release { base_digest } else { "" } }} \
        {{ if release == pinned_release { "--build-arg BASE_IMAGE=" + base_mirror } else { "" } }} \
        --target {{ if platform == "droidc" { "droidc" } else { "bootc" } }} \
        --build-arg IMAGE_REF={{registry}}/{{image}} \
        --tag localhost/{{image}}:{{release}}{{ if platform != "" { "-" + platform } else { "" } }} \
        .

# Build every Fedora image in images.toml. Entries on another base
# ([bases.<base>], such as Debian's) have their own Containerfile; see
# docs/debian.md.
build-all release="45":
    #!/usr/bin/env bash
    set -euo pipefail
    python3 -c 'import tomllib
    d = tomllib.load(open("images.toml","rb"))
    for name, i in d["images"].items():
        if i.get("base", d["defaults"]["base"]) == d["defaults"]["base"]:
            print(i.get("repo", name), i.get("platform", ""))' |
    while read -r image platform; do
        just build "$image" {{release}} "$platform"
    done

# Run bootc's checks against a local build.
lint image release="45":
    podman run --rm localhost/{{image}}:{{release}} bootc container lint

# Build the bring-up toolbox (toolbox/bringup) into localhost/bringup:<release>.
bringup release=pinned_release:
    podman build -f toolbox/bringup/Containerfile \
        --build-arg RELEASE={{release}} \
        --tag localhost/bringup:{{release}} \
        .

# On an aarch64 machine with /dev/kvm the bring-up QEMU boot tests run under
# KVM instead of TCG.
bringup-kvm := if arch() == "aarch64" { if path_exists("/dev/kvm") == "true" { "--device /dev/kvm" } else { "" } } else { "" }

# Run the bring-up toolbox's CI tests against a local build.
bringup-test release=pinned_release:
    podman run --rm -v ./toolbox/bringup/tests:/tests:ro,z localhost/bringup:{{release}} bash /tests/smoke.sh
    mkdir -p .bringup-work
    podman run --rm {{bringup-kvm}} -v ./toolbox/bringup/tests:/tests:ro,z -v ./.bringup-work:/work:z \
        localhost/bringup:{{release}} bash /tests/kernel.sh /work
