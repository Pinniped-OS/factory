#!/usr/bin/env bash
# Rebuild Fedora's labwc for Acrophoca with bevel.patch, which draws the
# raised edges of its window frames. Runs in a stage of its own
# (variant-packages in the Containerfile), on top of the finished variant, so
# none of the build tools reach the image. Leaves the RPM in /out.
#
# A labwc update the patch no longer fits must not stop Acrophoca's builds:
# the frames are then flat, which the theme allows for, and the build says so.
# Anything else that goes wrong fails.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
top=$(mktemp -d /var/tmp/labwc.XXXXXX)
srpm=$(rpm -q --qf '%{SOURCERPM}' labwc)

dnf -y install dnf5-plugins rpm-build patch
cd "${top}"
# The mirrors keep only the newest update, so a cached variant layer can be
# older than any source left to download.
dnf download --source "${srpm%.src.rpm}" || dnf download --source labwc
srpms=(labwc-*.src.rpm)
[[ ${#srpms[@]} == 1 && -f "${srpms[0]}" ]] || { echo "Want one source package, got: ${srpms[*]}" >&2; exit 1; }
dnf -y builddep "./${srpms[0]}"
rpm --define "_topdir ${top}/rpm" -i "${srpms[0]}"
spec=${top}/rpm/SPECS/labwc.spec

# ".pinniped1" after Fedora's release, so the rebuild replaces that build and
# Fedora's next one replaces the rebuild.
rpm_args=(
    --define "_topdir ${top}/rpm"
    --define "dist $(rpm --eval '%{?dist}').pinniped1"
    --define 'debug_package %{nil}'
    --define 'use_source_date_epoch_as_buildtime 1'
    --define '_buildhost pinniped-os'
)
rpmbuild -bp "${rpm_args[@]}" "${spec}"
source_dir=$(dirname "$(find "${top}/rpm/BUILD" -path '*/src/ssd/ssd-border.c' -print -quit)")/../..
if ! patch --dry-run -p1 -d "${source_dir}" < "${here}/bevel.patch"; then
    echo "::warning::bevel.patch doesn't fit ${srpms[0]}: Acrophoca keeps Fedora's labwc, with flat window frames"
    exit 0
fi

cp "${here}/bevel.patch" "${top}/rpm/SOURCES/pinniped-bevel.patch"
sed -i '0,/^Source0*:/s//Patch9445: pinniped-bevel.patch\n&/' "${spec}"
grep -q '^Patch9445:' "${spec}" || { echo "No Source line in labwc.spec to add the patch at" >&2; exit 1; }
# However the spec applies its patches, this one has to be in the source.
rpmbuild -bp "${rpm_args[@]}" "${spec}"
grep -rqs --include=ssd-border.c update_bevel "${top}/rpm/BUILD" \
    || { echo "The spec didn't apply bevel.patch" >&2; exit 1; }
rpmbuild -bb --nocheck "${rpm_args[@]}" "${spec}"

rpms=("${top}"/rpm/RPMS/*/labwc-[0-9]*.pinniped1.*.rpm)
[[ ${#rpms[@]} == 1 && -f "${rpms[0]}" ]] || { echo "No rebuilt labwc" >&2; exit 1; }
cp "${rpms[0]}" /out/
ls -l /out
