#!/usr/bin/env bash
# Run `make dtbs_check` on a few device trees and compare the schema warnings
# with a recorded baseline, so a regression shows and known upstream warnings
# don't fail the job (factory#284). The script knows nothing about one SoC:
# the caller names the kernel tree, the arch and the DTBs.
#
# Usage: tests/dtbs-check.sh TREE BASELINE_DIR OUT_DIR DTB...
#   TREE          a kernel tree with a .config that enables the SoC
#   BASELINE_DIR  one <board>.txt per DTB: the sorted warnings we accept
#   OUT_DIR       where the full log and the per-board warning lists go
#   DTB           path under arch/$ARCH/boot/dts, e.g. nvidia/tegra210-smaug.dtb
#
# Env: ARCH (default arm64). UPDATE=1 rewrites the baseline from this run.
#      dt-validate (the dtschema package) and dtc's build tools must be on PATH.
#
# A warning is one `<board>.dtb: ...` line from dtbs_check, with the build
# path stripped. The "from schema $id" follow-up lines are not compared.
# Exit 0 when there is no warning the baseline lacks, 1 when there is,
# 2 when the build itself fails or the arguments are wrong.
set -euo pipefail

if [ "$#" -lt 4 ]; then
    echo "usage: $0 TREE BASELINE_DIR OUT_DIR DTB..." >&2
    exit 2
fi
tree=$1
baseline=$2
out=$3
shift 3
arch=${ARCH:-arm64}

command -v dt-validate >/dev/null || { echo "dt-validate not found: install dtschema" >&2; exit 2; }
mkdir -p "$out" "$baseline"
out=$(cd "$out" && pwd)
baseline=$(cd "$baseline" && pwd)

# Remove old results so a DTB that no longer builds can't pass on stale output.
for dtb in "$@"; do
    rm -f "${tree}/arch/${arch}/boot/dts/${dtb}"
done

log=${out}/dtbs_check.log
if ! make -C "$tree" ARCH="$arch" -j"$(nproc)" CHECK_DTBS=y "$@" > "$log" 2>&1; then
    tail -n 40 "$log" >&2
    echo "make failed; see $log" >&2
    exit 2
fi

status=0
for dtb in "$@"; do
    name=$(basename "$dtb" .dtb)
    [ -f "${tree}/arch/${arch}/boot/dts/${dtb}" ] || { echo "$dtb was not built" >&2; exit 2; }
    # Lines look like "arch/arm64/boot/dts/nvidia/x.dtb: <node>: <message>".
    # Keep ours, drop the directory, sort.
    { grep -F "/${name}.dtb: " "$log" || true; } \
        | sed -E "s#^.*/${name}\.dtb: #${name}.dtb: #" | LC_ALL=C sort -u > "${out}/${name}.txt"
    count=$(wc -l < "${out}/${name}.txt")
    if [ "${UPDATE:-0}" = 1 ]; then
        cp "${out}/${name}.txt" "${baseline}/${name}.txt"
        echo "${name}: ${count} warnings (baseline updated)"
        continue
    fi
    if [ ! -f "${baseline}/${name}.txt" ]; then
        echo "${name}: no baseline at ${baseline}/${name}.txt" >&2
        status=1
        continue
    fi
    LC_ALL=C sort -u "${baseline}/${name}.txt" > "${out}/${name}.base"
    LC_ALL=C comm -13 "${out}/${name}.base" "${out}/${name}.txt" > "${out}/${name}.new"
    LC_ALL=C comm -23 "${out}/${name}.base" "${out}/${name}.txt" > "${out}/${name}.fixed"
    echo "${name}: ${count} warnings, $(wc -l < "${out}/${name}.new") new, $(wc -l < "${out}/${name}.fixed") gone"
    if [ -s "${out}/${name}.new" ]; then
        echo "New warnings for ${name}:" >&2
        sed 's/^/  /' "${out}/${name}.new" >&2
        status=1
    fi
    if [ -s "${out}/${name}.fixed" ]; then
        echo "Warnings gone for ${name} (shrink the baseline with UPDATE=1):"
        sed 's/^/  /' "${out}/${name}.fixed"
    fi
done
exit "$status"
