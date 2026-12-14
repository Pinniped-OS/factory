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

# The stamp is written last and the copy follows the documented order.
real_mv="$(command -v mv)"
real_cp="$(command -v cp)"
stubs="${work}/stubs"
mkdir -p "${stubs}"
cat > "${stubs}/mv" <<STUB
#!/usr/bin/env bash
case "\${!#}" in */.pinniped-rpi-previous/*) ;; *) basename "\${!#}" >> "${work}/mv.log" ;; esac
exec "${real_mv}" "\$@"
STUB
chmod +x "${stubs}/mv"

source_dir="${work}/fw2"
esp="${work}/esp2"
mkdir -p "${source_dir}/overlays" "${esp}"
for file in rpi-u-boot.bin start4.elf fixup4.dat config.txt bcm2711-rpi-4-b.dtb overlays/a.dtbo; do
    printf '%s-v1\n' "${file}" > "${source_dir}/${file}"
done
PATH="${stubs}:${PATH}" bash "${script}" "${source_dir}" "${esp}"
[[ "$(tail -n 1 "${work}/mv.log")" == .pinniped-rpi-sync-stamp ]]
log="$(grep -v '^\.pinniped' "${work}/mv.log" | tr '\n' ' ')"
[[ "${log}" == *"bcm2711-rpi-4-b.dtb"*"start4.elf"*"rpi-u-boot.bin"* ]]
[[ "${log}" == *"a.dtbo"*"fixup4.dat"*"rpi-u-boot.bin"* ]]
[[ "${log}" == *"start4.elf"*"rpi-u-boot.bin"* && "${log}" == *"fixup4.dat"*"rpi-u-boot.bin"* ]]
[[ "${log}" == *"config.txt"*"start4.elf"* ]]
grep -qx 'start4.elf-v1' "${esp}/start4.elf"
[[ -s "${esp}/.pinniped-rpi-sync-stamp" ]]

# A matching stamp skips the run, even if an ESP file was changed.
printf 'tampered\n' > "${esp}/start4.elf"
bash "${script}" "${source_dir}" "${esp}"
grep -qx 'tampered' "${esp}/start4.elf"
# Without the stamp the run repairs it.
rm "${esp}/.pinniped-rpi-sync-stamp"
bash "${script}" "${source_dir}" "${esp}"
grep -qx 'start4.elf-v1' "${esp}/start4.elf"
[[ -s "${esp}/.pinniped-rpi-sync-stamp" ]]
# A changed payload changes the stamp and is copied.
printf 'rpi-u-boot.bin-v2\n' > "${source_dir}/rpi-u-boot.bin"
bash "${script}" "${source_dir}" "${esp}"
grep -qx 'rpi-u-boot.bin-v2' "${esp}/rpi-u-boot.bin"

# A half-synced ESP without a stamp is completed on the next run.
source_dir="${work}/fw3"
esp="${work}/esp3"
mkdir -p "${source_dir}/overlays" "${esp}/overlays" "${esp}/EFI/BOOT"
for file in rpi-u-boot.bin start4.elf fixup4.dat config.txt bcm2711-rpi-4-b.dtb overlays/a.dtbo; do
    printf '%s-v2\n' "${file}" > "${source_dir}/${file}"
    printf '%s-v1\n' "${file}" > "${esp}/${file}"
done
printf 'bcm2711-rpi-4-b.dtb-v2\n' > "${esp}/bcm2711-rpi-4-b.dtb"
printf 'start4.elf-v2\n' > "${esp}/start4.elf"
printf 'partial' > "${esp}/fixup4.dat.tmp.AbCdEf"
printf 'shim\n' > "${esp}/EFI/BOOT/BOOTAA64.EFI"
bash "${script}" "${source_dir}" "${esp}"
for file in rpi-u-boot.bin start4.elf fixup4.dat config.txt bcm2711-rpi-4-b.dtb overlays/a.dtbo; do
    cmp "${source_dir}/${file}" "${esp}/${file}"
done
[[ -s "${esp}/.pinniped-rpi-sync-stamp" ]]
[[ -z "$(find "${esp}" -name '*.tmp.*' -print -quit)" ]]
grep -qx 'shim' "${esp}/EFI/BOOT/BOOTAA64.EFI"

# A copy that fails midway leaves no stamp and no U-Boot; the next run finishes.
source_dir="${work}/fw4"
esp="${work}/esp4"
mkdir -p "${source_dir}" "${esp}"
for file in rpi-u-boot.bin start4.elf fixup4.dat bcm2711-rpi-4-b.dtb; do
    printf '%s-v1\n' "${file}" > "${source_dir}/${file}"
done
cat > "${stubs}/cp" <<STUB
#!/usr/bin/env bash
case "\${!#}" in *fixup4.dat.tmp.*) exit 1 ;; esac
exec "${real_cp}" "\$@"
STUB
chmod +x "${stubs}/cp"
if PATH="${stubs}:${PATH}" bash "${script}" "${source_dir}" "${esp}"; then
    echo "Failing copy unexpectedly succeeded" >&2
    exit 1
fi
[[ ! -e "${esp}/.pinniped-rpi-sync-stamp" ]]
[[ -f "${esp}/bcm2711-rpi-4-b.dtb" && ! -e "${esp}/fixup4.dat" ]]
[[ ! -e "${esp}/rpi-u-boot.bin" ]]
[[ -z "$(find "${esp}" -name '*.tmp.*' -print -quit)" ]]
rm "${stubs}/cp"
bash "${script}" "${source_dir}" "${esp}"
for file in rpi-u-boot.bin start4.elf fixup4.dat bcm2711-rpi-4-b.dtb; do
    cmp "${source_dir}/${file}" "${esp}/${file}"
done
[[ -s "${esp}/.pinniped-rpi-sync-stamp" ]]

# A read-only ESP is skipped with exit 0 and nothing is written.
esp="${work}/esp5"
mkdir -p "${esp}"
cat > "${stubs}/findmnt" <<'STUB'
#!/usr/bin/env bash
echo 'ro,relatime,fmask=0022'
STUB
chmod +x "${stubs}/findmnt"
out="$(PATH="${stubs}:${PATH}" bash "${script}" "${source_dir}" "${esp}")"
[[ "${out}" == *"read-only"* ]]
[[ -z "$(find "${esp}" -type f -print -quit)" ]]
rm "${stubs}/findmnt"

# An ESP with too little free space is skipped with exit 0 and nothing is written.
cat > "${stubs}/df" <<'STUB'
#!/usr/bin/env bash
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
printf '/dev/fake 1000 990 10 99%% /boot/efi\n'
STUB
chmod +x "${stubs}/df"
out="$(PATH="${stubs}:${PATH}" bash "${script}" "${source_dir}" "${esp}")"
[[ "${out}" == *"free"* ]]
[[ -z "$(find "${esp}" -type f -print -quit)" ]]
rm "${stubs}/df"
# A skipped run is retried once there is room.
bash "${script}" "${source_dir}" "${esp}"
[[ -s "${esp}/.pinniped-rpi-sync-stamp" ]]

echo "rpi ESP sync tests passed"
