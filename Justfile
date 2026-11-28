# Local builds with podman. CI does the same thing through docker buildx.
#   just build harbor
#   just build monk 45
#   just build monk 45 droidc     (platform overlay: localhost/monk:45-droidc)

registry := "ghcr.io/pinniped-os"

default:
    @just --list

# Build one image into local container storage. platform adds an overlay
# from build_files/platforms/ and a tag suffix.
build image release="45" platform="":
    podman build \
        --build-arg IMAGE_NAME={{image}} \
        --build-arg IMAGE_PLATFORM={{platform}} \
        --build-arg RELEASE={{release}} \
        --target {{ if platform == "droidc" { "droidc" } else { "bootc" } }} \
        --build-arg IMAGE_REF={{registry}}/{{image}} \
        --tag localhost/{{image}}:{{release}}{{ if platform != "" { "-" + platform } else { "" } }} \
        .

# Build every image in images.toml.
build-all release="45":
    #!/usr/bin/env bash
    set -euo pipefail
    python3 -c 'import tomllib
    for name, i in tomllib.load(open("images.toml","rb"))["images"].items():
        print(i.get("repo", name), i.get("platform", ""))' |
    while read -r image platform; do
        just build "$image" {{release}} "$platform"
    done

# Run bootc's checks against a local build.
lint image release="45":
    podman run --rm localhost/{{image}}:{{release}} bootc container lint
