# Local builds with podman. CI does the same thing through docker buildx.
#   just build harbor
#   just build monk 45

registry := "ghcr.io/pinniped-os"

default:
    @just --list

# Build one image into local container storage.
build image release="45":
    podman build \
        --build-arg IMAGE_NAME={{image}} \
        --build-arg RELEASE={{release}} \
        --build-arg IMAGE_REF={{registry}}/{{image}} \
        --tag localhost/{{image}}:{{release}} \
        .

# Build every image in images.toml.
build-all release="45":
    #!/usr/bin/env bash
    set -euo pipefail
    for image in $(python3 -c 'import tomllib; print(" ".join(tomllib.load(open("images.toml","rb"))["images"]))'); do
        just build "$image" {{release}}
    done

# Run bootc's checks against a local build.
lint image release="45":
    podman run --rm localhost/{{image}}:{{release}} bootc container lint
