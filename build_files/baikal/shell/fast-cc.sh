#!/usr/bin/env bash
# Speeds up the 32-bit ARM build of the shell where the build machine has to
# emulate it. Some arm64 CI runners can't run 32-bit ARM programs, and under
# qemu-user the C++ takes about 95 minutes.
#
#   fast-cc.sh <root>   root: a Debian tree of the build machine's own arch
#                       with g++-arm-linux-gnueabihf (debian/Containerfile,
#                       baikal-cross-arm)
#
# Puts gcc and g++ in /usr/local/bin that hand each compile (-c) to that
# compiler, which runs without emulation, reading this stage's own headers.
# Everything else, linking included, stays with this stage's compiler. The
# two are builds of the same GCC, and the objects come out identical.
#
# Does nothing if there is no such tree, or if the compilers differ: Debian
# uploads the cross compiler separately, so it can lag.
set -euo pipefail
root="${1:?root}"
target=arm-linux-gnueabihf
[[ -x "${root}/usr/bin/${target}-g++" ]] || exit 0

if [[ -e "${root}/lib64/ld-linux-x86-64.so.2" ]]; then
    libs="${root}/usr/lib/x86_64-linux-gnu" loader=/lib64/ld-linux-x86-64.so.2
elif [[ -e "${root}/lib/ld-linux-aarch64.so.1" ]]; then
    libs="${root}/usr/lib/aarch64-linux-gnu" loader=/lib/ld-linux-aarch64.so.1
else
    exit 0
fi
# The path every program of that arch names as its loader.
if [[ ! -e "${loader}" ]]; then
    mkdir -p "$(dirname "${loader}")"
    ln -s "${libs}/$(basename "${loader}")" "${loader}"
fi

includes() { # <compiler> <language>
    "$1" -v -E -x "$2" /dev/null -o /dev/null 2>&1 \
        | sed -n '/^#include <...> search starts here:$/,/^End of search list.$/p' \
        | sed '1d;$d;s/^ */-isystem /' | tr '\n' ' '
}

for pair in gcc:c:cc g++:c++:c++; do
    IFS=: read -r name lang alias <<< "${pair}"
    ours="/usr/bin/${name}" fast="${root}/usr/bin/${target}-${name}"
    # Same version, and the same predefined macros (ABI, FPU, 64-bit time_t).
    if [[ "$("${ours}" --version | sed -n '1s/^[^ ]* //p')" != \
          "$(LD_LIBRARY_PATH="${libs}" "${fast}" --version | sed -n '1s/^[^ ]* //p')" ]] \
        || ! diff -q <("${ours}" -dM -E -x "${lang}" /dev/null | sort) \
            <(LD_LIBRARY_PATH="${libs}" "${fast}" -dM -E -x "${lang}" /dev/null | sort) > /dev/null; then
        echo "fast-cc: ${name} here and in ${root} differ; compiling with the one here"
        rm -f /usr/local/bin/{gcc,cc,g++,c++}
        exit 0
    fi
    cat > "/usr/local/bin/${name}" <<EOF
#!/bin/sh
# From build_files/baikal/shell/fast-cc.sh.
compile=
for arg; do
    case "\${arg}" in
        -c) compile=1 ;;
        # gcc given C++ needs the C++ headers: leave it to the usual one.
        *.cpp | *.cc | *.cxx | c++*) [ ${name} = g++ ] || exec ${ours} "\$@" ;;
    esac
done
[ -n "\${compile}" ] || exec ${ours} "\$@"
LD_LIBRARY_PATH=${libs} exec ${fast} "\$@" -nostdinc $(includes "${ours}" "${lang}")
EOF
    chmod +x "/usr/local/bin/${name}"
    ln -sf "${name}" "/usr/local/bin/${alias}"
done
echo "fast-cc: compiling with ${root}/usr/bin/${target}-g++"
