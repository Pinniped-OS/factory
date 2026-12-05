#!/usr/bin/env bash
# CI test for the bring-up toolbox, run inside the image: a real arm64
# cross kernel build and every tool a bring-up leans on, used the way a
# bring-up uses them. Fails on the first thing that doesn't work.
#
#   tests/kernel.sh WORKDIR
#
# 1. Fetch the kernel in kernel.ref and check it is the pinned commit.
# 2. Build defconfig Image.gz and the SM8450 board DTBs with LLVM through
#    ccache (pinniped-bringup kmake), and compile part of it with GCC.
# 3. dtbs_check an upstream SM8450 board, and prove the checker catches a
#    broken tree.
# 4. Boot the kernel in QEMU, directly and through UEFI, to a test init.
#    On an aarch64 machine with a usable /dev/kvm (pass --device /dev/kvm
#    to the container) QEMU runs under KVM; everywhere else it is TCG.
# 5. Android boot images: header v4 boot and init_boot (the razr's GKI
#    layout) and v2 with a DTB, unpacked again and compared; AVB footers
#    and a verification-off vbmeta.
# 6. Sparse and super images, round trip.
# 7. Build lk2nd, and parse the boot image it makes.
set -euo pipefail

here="$(dirname "$(readlink -f "$0")")"
work="${1:?usage: kernel.sh WORKDIR}"
mkdir -p "${work}"
work="$(readlink -f "${work}")"
logs="${work}/logs"
mkdir -p "${logs}"

group() { echo "::group::$*"; }
endgroup() { echo "::endgroup::"; }
fail() { echo "::error::$*" >&2; exit 1; }

# The kernel target is arm64 on every machine: an x86_64 box cross compiles,
# an aarch64 box builds with its own gcc.
if [[ "$(uname -m)" == aarch64 ]]; then
    cross=""
else
    cross="aarch64-linux-gnu-"
fi

read -r ktag ksha kurl < <(grep -v '^#' "${here}/kernel.ref" | grep '^v')
read -r _ ltag lsha lurl < <(grep '^lk2nd ' "${here}/kernel.ref")

# Fetch a tag shallowly and check it resolves to the pinned commit.
fetch() {
    local dir="$1" url="$2" tag="$3" sha="$4"
    if [[ ! -d "${dir}/.git" ]]; then
        git init -q "${dir}"
        git -C "${dir}" remote add origin "${url}"
    fi
    git -C "${dir}" fetch -q --depth 1 origin "refs/tags/${tag}"
    local got
    got="$(git -C "${dir}" rev-parse 'FETCH_HEAD^{commit}')"
    [[ "${got}" == "${sha}" ]] || fail "${url} ${tag} is ${got}, expected ${sha}"
    git -C "${dir}" checkout -q --force "${sha}"
    git -C "${dir}" clean -qfdx
}

group "Fetch Linux ${ktag}"
src="${work}/linux"
fetch "${src}" "${kurl}" "${ktag}" "${ksha}"
endgroup

out="${work}/out"
cd "${src}"

group "Build defconfig Image.gz and SM8450 DTBs (LLVM, ccache)"
ccache -z > /dev/null
start=$(date +%s)
pinniped-bringup kmake O="${out}" defconfig
pinniped-bringup kmake O="${out}" Image.gz qcom/sm8450-hdk.dtb qcom/sm8450-qrd.dtb \
    2>&1 | tee "${logs}/build.log" | tail -n 20
echo "Built in $(( $(date +%s) - start )) s"
for f in arch/arm64/boot/Image arch/arm64/boot/Image.gz \
    arch/arm64/boot/dts/qcom/sm8450-hdk.dtb arch/arm64/boot/dts/qcom/sm8450-qrd.dtb; do
    [[ -s "${out}/${f}" ]] || fail "no ${f}"
done
file "${out}/arch/arm64/boot/Image" | tee /dev/stderr | grep -q 'ARM64' || fail "Image is not an arm64 kernel"
grep -q 'Linux version' <(strings "${out}/arch/arm64/boot/Image") || fail "no version string in Image"
ccache -s | tee "${logs}/ccache.txt"
endgroup

group "Compile with the GCC cross toolchain"
PINNIPED_TOOLCHAIN=gcc pinniped-bringup kmake O="${work}/out-gcc" defconfig
PINNIPED_TOOLCHAIN=gcc pinniped-bringup kmake O="${work}/out-gcc" init/main.o kernel/fork.o
file "${work}/out-gcc/init/main.o" | grep -q 'ARM aarch64' || fail "GCC didn't make an aarch64 object"
endgroup

group "dtbs_check"
pinniped-bringup kmake O="${out}" CHECK_DTBS=y qcom/sm8450-hdk.dtb \
    > "${logs}/dtbs_check-sm8450-hdk.log" 2>&1 || {
    cat "${logs}/dtbs_check-sm8450-hdk.log"
    fail "dtbs_check failed to run on sm8450-hdk"
}
echo "sm8450-hdk: $(grep -c 'dtb: ' "${logs}/dtbs_check-sm8450-hdk.log" || true) schema warnings"
# A tree with a node no binding knows, which dtbs_check must flag.
dts=arch/arm64/boot/dts/qcom
cat > "${dts}/pinniped-selftest.dts" <<'EOF'
#include "sm8450-hdk.dts"
/ {
	pinniped-selftest {
		compatible = "pinniped,selftest-unknown";
	};
};
EOF
echo 'dtb-$(CONFIG_ARCH_QCOM) += pinniped-selftest.dtb' >> "${dts}/Makefile"
pinniped-bringup kmake O="${out}" CHECK_DTBS=y qcom/pinniped-selftest.dtb \
    > "${logs}/dtbs_check-selftest.log" 2>&1 || true
if ! grep -q 'pinniped,selftest-unknown' "${logs}/dtbs_check-selftest.log"; then
    cat "${logs}/dtbs_check-selftest.log"
    fail "dtbs_check didn't flag a compatible with no binding"
fi
echo "dtbs_check flagged the broken tree, as it should"
git checkout -q -- "${dts}/Makefile"
rm -f "${dts}/pinniped-selftest.dts"
endgroup

group "Test init and initramfs"
"${cross}gcc" -O2 -static -nostdlib -ffreestanding -fno-stack-protector \
    -mgeneral-regs-only -no-pie -Wl,--build-id=none -o "${work}/init" "${here}/init.c"
file "${work}/init" | grep -q 'ARM aarch64' || fail "test init isn't aarch64"
gcc -O2 -o "${work}/gen_init_cpio" usr/gen_init_cpio.c
cat > "${work}/initramfs.list" <<EOF
dir /dev 0755 0 0
nod /dev/console 0600 0 0 c 5 1
file /init ${work}/init 0755 0 0
EOF
"${work}/gen_init_cpio" "${work}/initramfs.list" > "${work}/initramfs.cpio"
endgroup

marker=PINNIPED-BRINGUP-BOOT-OK
append="console=ttyAMA0 rdinit=/init panic=-1"

# KVM only works when the guest and the host are both arm64, and only if the
# container was given /dev/kvm. Probe it with a guest that never starts
# (-S): a working QEMU waits and is killed by timeout (124); a broken KVM
# exits at once. TCG is the fallback and the x86_64 host's only choice.
machine=(-M virt -cpu max)
accel=tcg
if [[ "$(uname -m)" == aarch64 && -c /dev/kvm ]]; then
    rc=0
    timeout 5 qemu-system-aarch64 -M virt,gic-version=host -cpu host -enable-kvm -smp 2 -m 256 \
        -S -nographic -monitor none -serial none < /dev/null > /dev/null 2>&1 || rc=$?
    if (( rc == 124 )); then
        machine=(-M "virt,gic-version=host" -cpu host -enable-kvm)
        accel=kvm
    else
        echo "::warning::/dev/kvm is there but QEMU can't use it (exit ${rc}), booting under TCG"
    fi
fi
echo "QEMU acceleration: ${accel}"
boot() {
    local name="$1"
    shift
    local log="${logs}/qemu-${name}.log"
    timeout 900 qemu-system-aarch64 "${machine[@]}" -smp 2 -m 1024 \
        -nographic -no-reboot -monitor none -serial "file:${log}" \
        -kernel "${out}/arch/arm64/boot/Image" -initrd "${work}/initramfs.cpio" \
        -append "${append}" "$@" < /dev/null || true
    if grep -q "${marker}" "${log}"; then
        echo "${name}: booted to init (${accel})"
        grep -m1 'Linux version' "${log}" || true
    else
        tail -n 60 "${log}" || true
        fail "${name}: the kernel didn't reach the test init"
    fi
}

group "Boot in QEMU (direct)"
boot direct
endgroup

group "Boot in QEMU (UEFI, edk2)"
edk2=""
for f in /usr/share/edk2/aarch64/QEMU_EFI.fd /usr/share/edk2/aarch64/QEMU_EFI.silent.fd; do
    [[ -e "${f}" ]] && edk2="${f}" && break
done
[[ -n "${edk2}" ]] || fail "no edk2 aarch64 firmware"
boot uefi -bios "${edk2}"
endgroup

group "Android boot images"
img="${work}/bootimg"
rm -rf "${img}" && mkdir -p "${img}"
kernel_gz="${out}/arch/arm64/boot/Image.gz"
dtb="${out}/arch/arm64/boot/dts/qcom/sm8450-hdk.dtb"
# Header v4, as on Android 13 GKI phones such as the razr+ 2023: kernel in
# boot, ramdisk in init_boot.
mkbootimg --header_version 4 --kernel "${kernel_gz}" \
    --os_version 13.0.0 --os_patch_level 2023-06 --output "${img}/boot.img"
mkbootimg --header_version 4 --ramdisk "${work}/initramfs.cpio" --output "${img}/init_boot.img"
unpack_bootimg --boot_img "${img}/boot.img" --out "${img}/boot" | tee "${img}/boot.txt"
grep -qi 'header version: 4' "${img}/boot.txt" || fail "boot.img isn't header v4"
cmp "${kernel_gz}" "${img}/boot/kernel" || fail "kernel changed in the v4 boot.img round trip"
unpack_bootimg --boot_img "${img}/init_boot.img" --out "${img}/init_boot" > /dev/null
cmp "${work}/initramfs.cpio" "${img}/init_boot/ramdisk" || fail "ramdisk changed in the init_boot round trip"
# Header v2 with one DTB, as on older Qualcomm phones.
mkbootimg --header_version 2 --kernel "${kernel_gz}" --ramdisk "${work}/initramfs.cpio" \
    --dtb "${dtb}" --pagesize 4096 --base 0 --kernel_offset 0x8000 \
    --ramdisk_offset 0x1000000 --dtb_offset 0x1f00000 --tags_offset 0x100 \
    --cmdline "console=ttyMSM0,115200" --output "${img}/boot-v2.img"
unpack_bootimg --boot_img "${img}/boot-v2.img" --out "${img}/boot-v2" > /dev/null
cmp "${dtb}" "${img}/boot-v2/dtb" || fail "DTB changed in the v2 boot.img round trip"
cmp "${kernel_gz}" "${img}/boot-v2/kernel" || fail "kernel changed in the v2 boot.img round trip"
# AVB: a hash footer on boot, and the verification-off vbmeta a bring-up flashes.
avbtool add_hash_footer --image "${img}/boot.img" --partition_name boot \
    --partition_size $(( 96 * 1024 * 1024 ))
avbtool info_image --image "${img}/boot.img" | tee "${img}/avb.txt" | grep -q 'Hash descriptor' \
    || fail "no AVB hash descriptor on boot.img"
avbtool make_vbmeta_image --flags 2 --padding_size 4096 --output "${img}/vbmeta-off.img"
avbtool info_image --image "${img}/vbmeta-off.img" | grep -Eq 'Flags: +2' \
    || fail "vbmeta-off.img doesn't have verification disabled"
endgroup

group "Sparse and super images"
sp="${work}/sparse"
rm -rf "${sp}" && mkdir -p "${sp}"
truncate -s 8M "${sp}/root.img"
mkfs.ext4 -q -F -L pinniped "${sp}/root.img"
img2simg "${sp}/root.img" "${sp}/root.simg"
simg2img "${sp}/root.simg" "${sp}/root.back"
cmp "${sp}/root.img" "${sp}/root.back" || fail "sparse image round trip changed the image"
lpmake --metadata-size 65536 --super-name super --metadata-slots 2 \
    --device super:$(( 64 * 1024 * 1024 )) --group main:$(( 32 * 1024 * 1024 )) \
    --partition system_a:readonly:$(( 8 * 1024 * 1024 )):main \
    --image system_a="${sp}/root.img" --output "${sp}/super.img"
lpdump "${sp}/super.img" | grep -q system_a || fail "lpdump can't see system_a"
mkdir -p "${sp}/unpacked"
lpunpack "${sp}/super.img" "${sp}/unpacked"
cmp "${sp}/root.img" "${sp}/unpacked/system_a.img" || fail "super image round trip changed system_a"
endgroup

group "Build lk2nd ${ltag}"
lk="${work}/lk2nd"
fetch "${lk}" "${lurl}" "${ltag}" "${lsha}"
make -C "${lk}" -j"$(nproc)" TOOLCHAIN_PREFIX=arm-none-eabi- lk2nd-msm8916 \
    > "${logs}/lk2nd.log" 2>&1 || { tail -n 40 "${logs}/lk2nd.log"; fail "lk2nd didn't build"; }
lkimg="${lk}/build-lk2nd-msm8916/lk2nd.img"
[[ -s "${lkimg}" ]] || fail "no lk2nd.img"
# lk2nd's header has non-UTF-8 bytes in its cmdline field, which
# unpack_bootimg can't decode, so read the v0 header directly: magic, a
# payload, a sane page size, and a file long enough to hold the payload.
python3 - "${lkimg}" <<'PY' || fail "lk2nd.img isn't a valid Android boot image"
import struct, sys
data = open(sys.argv[1], "rb").read()
magic = data[:8]
kernel_size, _, _, _, _, _, _, page_size = struct.unpack_from("<8I", data, 8)
assert magic == b"ANDROID!", magic
assert kernel_size > 0, "empty payload"
assert page_size in (2048, 4096), page_size
assert len(data) >= page_size + kernel_size, (len(data), page_size, kernel_size)
print(f"lk2nd.img: Android boot image, payload {kernel_size} bytes, page size {page_size}")
PY
echo "lk2nd.img: $(stat -c %s "${lkimg}") bytes"
endgroup

echo "Every bring-up check passed."
