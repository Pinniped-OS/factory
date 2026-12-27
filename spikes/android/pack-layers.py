#!/usr/bin/env python3
"""Makes an image whose layers are the given tar files, as they are.

    pack-layers.py <name> <linux/amd64|linux/arm64> <layer.tar>... | docker load

`docker import` makes one layer of a whole Android root, so any change to
any partition is a new copy of all of them. Here each partition is a layer
of its own, and a layer's digest is its tar file's: a partition that didn't
change between two builds is the same layer in both, and a registry or a
machine that has it doesn't fetch it again.

The image's date is fixed and its configuration holds nothing else that
varies, so the same tar files give the same image.

The same file is in Pinniped-OS/aosp (scripts/) and in the factory
(spikes/android/): the one exports a build, the other imports one from
AOSP's CI. Keep them alike.
"""
import hashlib
import io
import json
import os
import sys
import tarfile

EPOCH = "1970-01-01T00:00:00Z"


def digest(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def add_bytes(out, name, data):
    info = tarfile.TarInfo(name)
    info.size = len(data)
    out.addfile(info, io.BytesIO(data))


def main():
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    name, platform, layers = sys.argv[1], sys.argv[2], sys.argv[3:]
    os_name, _, arch = platform.partition("/")
    if os_name != "linux" or arch not in ("amd64", "arm64"):
        sys.exit(f"Unknown platform {platform}")

    digests = [digest(p) for p in layers]
    config = json.dumps({
        "architecture": arch,
        "os": "linux",
        "created": EPOCH,
        "config": {},
        "rootfs": {"type": "layers", "diff_ids": [f"sha256:{d}" for d in digests]},
        "history": [{"created": EPOCH, "comment": os.path.basename(p)} for p in layers],
    }, sort_keys=True).encode()
    config_name = hashlib.sha256(config).hexdigest() + ".json"
    manifest = json.dumps([{
        "Config": config_name,
        "RepoTags": [name],
        "Layers": [f"{d}/layer.tar" for d in digests],
    }]).encode()

    with tarfile.open(fileobj=sys.stdout.buffer, mode="w|") as out:
        add_bytes(out, config_name, config)
        seen = set()
        for path, d in zip(layers, digests):
            if d in seen:
                continue
            seen.add(d)
            info = tarfile.TarInfo(f"{d}/layer.tar")
            info.size = os.path.getsize(path)
            with open(path, "rb") as f:
                out.addfile(info, f)
        add_bytes(out, "manifest.json", manifest)
    for path, d in zip(layers, digests):
        print(f"{os.path.basename(path)} sha256:{d}", file=sys.stderr)


if __name__ == "__main__":
    main()
