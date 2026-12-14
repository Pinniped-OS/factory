#!/usr/bin/env bash
# Runs inside a bootc image's container for idevice-bootc-none.yml
# (factory#298), with the output directory mounted at /out. Nothing here
# changes the image: each podman run starts from the image again.
#
#   initramfs-in-image.sh export <dir>
#       Copy the image's initramfs and vmlinuz to /out/<dir>/ and record the
#       dracut drop-ins, package versions and ostree's prepare-root.conf.
#   initramfs-in-image.sh rebuild <name> [--without <drop-in>] [--with <file>]
#                                 [<dracut args>]
#       Regenerate the initramfs as Fedora's bootc docs do, into
#       /out/<name>.img, with its log in /out/<name>-dracut.log. --without
#       removes a file from /usr/lib/dracut/dracut.conf.d first; --with
#       copies a file into it (a test-only drop-in, such as the VM one).
#   initramfs-in-image.sh modules <drop-in>
#       For every name in the drop-in's drivers and filesystems lists, print
#       "<name> <file>", where <file> is the module's file name, "(builtin)",
#       or "MISSING".
set -euo pipefail

confd=/usr/lib/dracut/dracut.conf.d

kver() {
    local kvers=(/usr/lib/modules/*)
    if [[ ${#kvers[@]} -ne 1 ]]; then
        echo "expected one kernel, found: ${kvers[*]}" >&2
        exit 1
    fi
    basename "${kvers[0]}"
}

cmd=${1:?usage: $0 export|rebuild|modules ...}
shift
case "${cmd}" in
export)
    dir=/out/${1:?export needs a directory}
    k=$(kver)
    mkdir -p "${dir}"
    cp "/usr/lib/modules/${k}/initramfs.img" "/usr/lib/modules/${k}/vmlinuz" "${dir}/"
    {
        echo "kernel ${k}"
        rpm -q kernel-core kernel-modules kernel-modules-extra dracut ostree bootc systemd || true
        echo "--- ${confd}"
        for f in "${confd}"/*.conf; do
            echo "# ${f}"
            cat "${f}"
        done
        echo "--- /usr/lib/ostree/prepare-root.conf"
        cat /usr/lib/ostree/prepare-root.conf 2>/dev/null || echo "(none)"
    } > "${dir}/image-info.log"
    ;;
rebuild)
    name=${1:?rebuild needs a name}
    shift
    if [[ ${1:-} == --without ]]; then
        rm -v "${confd}/${2:?--without needs a file name}"
        shift 2
    fi
    if [[ ${1:-} == --with ]]; then
        cp -v "${2:?--with needs a file}" "${confd}/"
        shift 2
    fi
    k=$(kver)
    status=0
    env DRACUT_NO_XATTR=1 dracut -vf "/out/${name}.img" "$@" "${k}" \
        > "/out/${name}-dracut.log" 2>&1 || status=$?
    echo "dracut exit ${status}" >> "/out/${name}-dracut.log"
    exit "${status}"
    ;;
modules)
    dropin=${1:?modules needs a drop-in path}
    k=$(kver)
    drivers=""
    filesystems=""
    # shellcheck disable=SC1090  # the drop-in under test
    . "${dropin}"
    for m in ${drivers} ${filesystems}; do
        if f=$(modinfo -k "${k}" -n "${m}" 2>/dev/null); then
            case "${f}" in
            /*) echo "${m} $(basename "${f}")" ;;
            *) echo "${m} (builtin)" ;;
            esac
        elif grep -q "/${m//-/_}\.ko$" \
            < <(tr - _ < "/usr/lib/modules/${k}/modules.builtin"); then
            echo "${m} (builtin)"
        else
            echo "${m} MISSING"
        fi
    done
    ;;
*)
    echo "unknown command ${cmd}" >&2
    exit 2
    ;;
esac
