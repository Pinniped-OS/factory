#!/usr/bin/env bash
# Rebuild Fedora's plasma-nm for Harp with wireless-status.patch (factory#393).
# Runs in a stage of its own (variant-packages in the Containerfile), on top of
# the finished Harp variant, so none of the build tools reach the image.
# Leaves in /out the rebuilt RPMs of the subpackages Harp has installed.
#
# Drop this directory once Fedora's plasma-nm has the fix: the patch then no
# longer applies, and this step fails.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
top=$(mktemp -d /var/tmp/plasma-nm.XXXXXX)

srpm=$(rpm -q --qf '%{SOURCERPM}' plasma-nm)
installed=$(rpm -qa --qf '%{NAME} %{SOURCERPM}\n' | awk -v s="${srpm}" '$2 == s { print $1 }' | sort)
echo "Rebuilding ${srpm} for: ${installed//$'\n'/ }"

dnf -y install dnf5-plugins rpm-build
cd "${top}"
# The mirrors keep only the newest update, so a cached variant layer can be
# older than any source left to download.
dnf download --source "${srpm%.src.rpm}" || dnf download --source plasma-nm
srpms=(plasma-nm-*.src.rpm)
[[ ${#srpms[@]} == 1 && -f "${srpms[0]}" ]] || { echo "Want one source package, got: ${srpms[*]}" >&2; exit 1; }
dnf -y builddep "./${srpms[0]}"

rpm --define "_topdir ${top}/rpm" -i "${srpms[0]}"
spec=${top}/rpm/SPECS/plasma-nm.spec
cp "${here}/wireless-status.patch" "${top}/rpm/SOURCES/pinniped-wireless-status.patch"
sed -i '0,/^Source0*:/s//Patch9393: pinniped-wireless-status.patch\n&/' "${spec}"
grep -q '^Patch9393:' "${spec}" || { echo "No Source line in plasma-nm.spec to add the patch at" >&2; exit 1; }

# ".pinniped1" after Fedora's release, so the rebuild replaces that build and
# Fedora's next one replaces the rebuild.
rpm_args=(
    --define "_topdir ${top}/rpm"
    --define "dist $(rpm --eval '%{?dist}').pinniped1"
    --define 'debug_package %{nil}'
    --define 'use_source_date_epoch_as_buildtime 1'
    --define '_buildhost pinniped-os'
)
# However the spec applies its patches, this one has to be in the source.
rpmbuild -bp "${rpm_args[@]}" "${spec}"
grep -rqs --include=wirelessstatus.cpp 'connection with no profile' "${top}/rpm/BUILD" \
    || { echo "The spec didn't apply wireless-status.patch" >&2; exit 1; }
rpmbuild -bb --nocheck "${rpm_args[@]}" "${spec}"

for name in ${installed}; do
    rpms=("${top}"/rpm/RPMS/*/"${name}"-[0-9]*.pinniped1.*.rpm)
    [[ ${#rpms[@]} == 1 && -f "${rpms[0]}" ]] || { echo "No rebuilt ${name}" >&2; exit 1; }
    cp "${rpms[0]}" /out/
done
ls -l /out
