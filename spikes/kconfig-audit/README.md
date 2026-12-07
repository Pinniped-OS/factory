# Kernel config audit

Checks a Fedora aarch64 kernel against the options the next device families need
(PinePhone, Tegra210, SM8350, SM8450/SM8475) and writes a config fragment with
what is missing. The results for Fedora 45 are in
[`docs/kernel-config-audit.md`](../../docs/kernel-config-audit.md) (factory#249).

This is a tool you run by hand, not a CI check: it needs the image's kernel and a
kernel source tree, and nothing in the build depends on it.

## Run it

```bash
# 1. The resolved config, initramfs and DTBs of the image. `podman create` does
#    not run the image.
cid=$(podman create --platform linux/arm64 ghcr.io/pinniped-os/monk:45 /bin/true)
podman cp "$cid:/usr/lib/modules" work/modules
podman rm "$cid"
ver=$(ls work/modules)

# 2. Fedora's dist-git configs, pinned by commit.
for b in f45 rawhide; do
  sha=$(git ls-remote https://src.fedoraproject.org/rpms/kernel.git "refs/heads/$b" | cut -f1)
  curl -fsSL -o "work/$b.config" \
    "https://src.fedoraproject.org/rpms/kernel/raw/$sha/f/kernel-aarch64-fedora.config"
done

# 3. The kernel source for the shipped version, only to validate the fragments.
git clone --depth 1 --branch v7.3 https://github.com/torvalds/linux work/linux

# 4. The initramfs file list: one path per line (any cpio lister works).
#    work/initramfs.lst

python3 -I spikes/kconfig-audit/audit.py \
  --shipped "work/modules/$ver/config" --f45 work/f45.config --rawhide work/rawhide.config \
  --initramfs work/initramfs.lst --tree work/linux --out work/out
```

`work/out/tables/*.md` hold the tables and `work/out/*.config` the fragments;
`--tree` makes it merge each fragment onto the shipped config with the kernel's
`merge_config.sh` and `make olddefconfig` and print what each option became.

The option lists are in `families.py`. Add a row there, with the device that
needs it, and rerun. Every row should come from a compatible string in a device
tree the kernel builds: run `scripts/dtc/dt_to_config --config <config> <dtb>`
from the kernel tree to find the driver and symbol, then check the symbol in the
Kconfig files.
