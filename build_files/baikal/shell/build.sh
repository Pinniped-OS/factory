#!/usr/bin/env bash
# Builds the AsteroidOS shell from source on Debian forky, into /usr.
# stage.sh runs it in a build stage and packs what it added.
# One component: build.sh <name>. All of them, in order: build.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work="${WORK:-/build}"
META_ASTEROID_REV=dfa7d85
jobs="$(nproc)"
# Debian keeps qdbusxml2cpp and friends out of PATH.
export PATH="/usr/lib/qt6/bin:/usr/lib/qt6/libexec:${PATH}"
mkdir -p "${work}"

# 26 fetches from GitHub in a few minutes: one refused (a 403, in CI) or
# dropped must not cost the whole build.
retry() { # <git arguments>
    local try
    for try in 1 2 3 4; do
        git "$@" && return
        [[ ${try} -lt 4 ]] || return 1
        echo "git $* failed; trying again in $((try * 20))s" >&2
        sleep $((try * 20))
    done
}

fetch() { # <dir> <owner/repo> <commit>
    if [[ ! -d "$1/.git" ]]; then
        git init -q "$1"
        git -C "$1" remote add origin "https://github.com/$2"
    fi
    retry -C "$1" fetch -q --depth 1 origin "$3"
    git -C "$1" checkout -q -f FETCH_HEAD
    git -C "$1" clean -q -fdx
    retry -C "$1" submodule -q update --init --depth 1
}

meta="${work}/meta-asteroid"
if [[ ! -d "${meta}/.git" ]]; then
    retry clone -q https://github.com/AsteroidOS/meta-asteroid "${meta}"
fi
git -C "${meta}" checkout -q "${META_ASTEROID_REV}"

# What meta-asteroid's recipes do around the build, for the components that
# need it. Each case names the recipe it follows.
configure_args=""
qmake_args=""
cmake_args=""
before() {
    configure_args=""
    qmake_args=""
    cmake_args=""
    case "$1" in
        timed) # timed_git.bb: no tests, and the header the build looks for
            sed -i 's/SUBDIRS += src tests tools/SUBDIRS += src tools/' timed.pro
            mkdir -p src/h/timed-qt6
            cp src/lib/qmacro.h src/h/timed-qt6/
            ;;
        mapplauncherd) # mapplauncherd_git.bb
            sed -i '/Target for documentation/,$d' CMakeLists.txt
            sed -i 's@-L/lib -lsystemd-daemon@-lsystemd@' src/launcherlib/CMakeLists.txt
            cp "${meta}/recipes-nemomobile/mapplauncherd/mapplauncherd/booster-generic.service" \
                src/booster-generic/booster-generic.service
            ;;
        mapplauncherd-qt) # mapplauncherd-qt_git.bb
            cp "${meta}/recipes-nemomobile/mapplauncherd/mapplauncherd-qt/booster-qt6.service" \
                data/booster-qt6.service
            ;;
        mapplauncherd-booster-asteroid) # mapplauncherd-booster-asteroid_git.bb
            sed -i 's@INCLUDEPATH += /usr/include/applauncherd/@INCLUDEPATH += /usr/include/applauncherd /usr/include/mdeclarativecache6/@' \
                booster-asteroid.pro
            ;;
        mkcal) # mkcal_git.bb, against Debian's KCalendarCore
            cmake_args="-DBUILD_TESTS=OFF -DBUILD_PLUGINS=OFF -DENABLE_QT6=ON"
            ;;
        libconnman-qt) # libconnman-qt_git.bb
            qmake_args="CONFIG+=no-module-prefix VERSION=1.3.3"
            ;;
        usb-moded) # usb-moded_git.bb, without connman
            sed -i 's@systemd-daemon@systemd@' configure.ac
            configure_args="--enable-systemd --enable-app-sync"
            ;;
    esac
}
after() {
    case "$1" in
        mlite) # mlite_git.bb
            (cd src && cp ./*.h MDConfGroup MNotificationGroup MRemoteAction MExport \
                MDesktopEntry MNotification MGConfItem /usr/include/mlite6/)
            ;;
        usb-moded) # usb-moded_git.bb: what libusb-moded-qt builds against
            install -m 644 -D -t /usr/include/usb-moded src/usb_moded-dbus.h \
                src/usb_moded-modes.h src/usb_moded-appsync-dbus.h src/com.meego.usb_moded.xml
            install -m 644 -D usb_moded.pc /usr/lib/pkgconfig/usb_moded.pc
            ;;
        asteroid-icons-ion) # asteroid-icons-ion_git.bb
            install -d /usr/share/icons/asteroid
            cp src/* /usr/share/icons/asteroid/
            ;;
        asteroid-wallpapers) # asteroid-wallpapers_git.bb
            install -d /usr/share/asteroid-launcher/wallpapers
            find . -mindepth 1 -maxdepth 1 -type d -not -empty -not -name '.*' \
                -exec cp -R {} /usr/share/asteroid-launcher/wallpapers/ \;
            ;;
        libusb-moded-qt) # usb-moded-qt6_git.bb
            install -m 644 -D "${meta}/recipes-nemomobile/usb-moded/usb-moded-qt6/usb-moded-qt6.pc" \
                /usr/lib/pkgconfig/usb-moded-qt6.pc
            ;;
    esac
}

build_one() {
    local name="$1" repo="$2" rev="$3" kind="$4" recipe="$5"
    local src="${work}/${name}"
    echo "=== ${name} (${kind}) ${rev:0:12}"
    fetch "${src}" "${repo}" "${rev}"
    if [[ "${recipe}" != "-" ]]; then
        # Only the patches the recipe lists, in its order.
        { grep -o 'file://[^ ]*\.patch' "${meta}/${recipe}" || true; } | sed 's@file://@@' | while read -r p; do
            echo "--- patch ${p}"
            # Patches sit in a directory named for the recipe, beside it.
            git -C "${src}" apply "${meta}/${recipe%_*.bb}/${p}"
        done
    fi
    cd "${src}"
    before "${name}"
    case "${kind}" in
        make)
            # These Makefiles default DESTDIR to a test directory.
            make -j"${jobs}"
            make install DESTDIR=
            ;;
        autotools)
            [[ -x ./autogen.sh ]] && NOCONFIGURE=1 ./autogen.sh || autoreconf -fi
            # shellcheck disable=SC2086
            ./configure --prefix=/usr --sysconfdir=/etc --localstatedir=/var ${configure_args}
            make -j"${jobs}"
            make install
            ;;
        qmake)
            # forky's compiler and Qt are newer than the ones these were
            # written for, so warnings can't stay errors.
            { grep -rl --include='*.pro' --include='*.pri' -- '-Werror' . || true; } \
                | xargs -r sed -i 's/-Werror\b//g'
            # shellcheck disable=SC2086
            qmake6 PREFIX=/usr ${qmake_args}
            make -j"${jobs}"
            make install
            ;;
        cmake)
            # shellcheck disable=SC2086
            cmake -B build -G Ninja -DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_BUILD_TYPE=Release ${cmake_args}
            cmake --build build -j"${jobs}"
            cmake --install build
            ;;
        files) ;;
        *) echo "unknown build kind ${kind}" >&2; exit 1 ;;
    esac
    after "${name}"
    ldconfig
}

# FROM=<name> skips everything before that component.
only="${1:-}"
from="${FROM:-}"
while IFS=$'\t' read -r name repo rev kind recipe; do
    [[ -z "${name}" || "${name}" == \#* ]] && continue
    [[ -n "${only}" && "${only}" != "${name}" ]] && continue
    if [[ -n "${from}" ]]; then
        [[ "${from}" == "${name}" ]] || continue
        from=""
    fi
    build_one "${name}" "${repo}" "${rev}" "${kind}" "${recipe}"
done < "${here}/components.tsv"
