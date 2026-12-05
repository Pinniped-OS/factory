#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
script="${root}/system_files/platforms/rpi/usr/libexec/pinniped-os/rpi-esp-sync"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
source_dir="${work}/firmware"
esp="${work}/esp"
mkdir -p "${source_dir}/overlays" "${esp}/EFI/BOOT"
printf 'firmware-v1\n' > "${source_dir}/start4.elf"
printf 'overlay-v1\n' > "${source_dir}/overlays/test.dtbo"
printf 'shim\n' > "${esp}/EFI/BOOT/BOOTAA64.EFI"

bash "${script}" "${source_dir}" "${esp}"
cmp "${source_dir}/start4.elf" "${esp}/start4.elf"
cmp "${source_dir}/overlays/test.dtbo" "${esp}/overlays/test.dtbo"
[[ ! -e "${esp}/.pinniped-rpi-previous" ]]

printf 'firmware-v2\n' > "${source_dir}/start4.elf"
printf 'overlay-v2\n' > "${source_dir}/overlays/test.dtbo"
bash "${script}" "${source_dir}" "${esp}"
cmp "${source_dir}/start4.elf" "${esp}/start4.elf"
grep -qx 'firmware-v1' "${esp}/.pinniped-rpi-previous/start4.elf"
grep -qx 'overlay-v1' "${esp}/.pinniped-rpi-previous/overlays/test.dtbo"
bash "${script}" "${source_dir}" "${esp}"
grep -qx 'firmware-v1' "${esp}/.pinniped-rpi-previous/start4.elf"
grep -qx 'shim' "${esp}/EFI/BOOT/BOOTAA64.EFI"
[[ -z "$(find "${esp}" -name '*.tmp.*' -print -quit)" ]]
if bash "${script}" "${work}/missing" "${esp}"; then
    echo "Missing payload unexpectedly succeeded" >&2
    exit 1
fi
echo "rpi ESP sync tests passed"
