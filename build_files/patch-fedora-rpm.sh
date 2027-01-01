#!/usr/bin/env bash
# Rebuild one of Fedora's packages with a patch of ours, for a variant's
# build_files/<variant>/<package>/build.sh. Runs in a stage of its own
# (variant-packages in the Containerfile), on top of the finished variant, so
# none of the build tools reach the image. Leaves the RPM in /out.
#
#   patch-fedora-rpm.sh PACKAGE PATCH PROOF_FILE PROOF_TEXT WITHOUT [PREP]
#
# PROOF_TEXT is something the patch adds to a source file called PROOF_FILE.
# WITHOUT says what the variant lacks when the patch no longer fits: that must
# not stop its builds, so it then keeps Fedora's package and the build log
# warns. Anything else that goes wrong fails.
# PREP is a command for the end of %prep, in the source, for what a patch can't
# reach because the spec unpacks it after its patches.
set -euo pipefail

package=$1 patch=$(realpath "$2") proof_file=$3 proof_text=$4 without=$5 prep=${6:-}
top=$(mktemp -d "/var/tmp/${package}.XXXXXX")
srpm=$(rpm -q --qf '%{SOURCERPM}' "${package}")

dnf -y install dnf5-plugins rpm-build patch
cd "${top}"
# The mirrors keep only the newest update, so a cached variant layer can be
# older than any source left to download.
dnf download --source "${srpm%.src.rpm}" || dnf download --source "${package}"
srpms=("${package}"-*.src.rpm)
[[ ${#srpms[@]} == 1 && -f "${srpms[0]}" ]] || { echo "Want one source package, got: ${srpms[*]}" >&2; exit 1; }
dnf -y builddep "./${srpms[0]}"
rpm --define "_topdir ${top}/rpm" -i "${srpms[0]}"
spec=${top}/rpm/SPECS/${package}.spec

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
# Where the patch's first file is, less its path in the patch.
first=$(sed -n 's#^+++ b/##p' "${patch}" | head -1)
found=$(find "${top}/rpm/BUILD" -path "*/${first}" -print -quit)
[[ -n "${found}" ]] || { echo "${srpms[0]} has no ${first}" >&2; exit 1; }
if ! patch --dry-run -p1 -d "${found%/"${first}"}" < "${patch}"; then
    echo "::warning::$(basename "${patch}") doesn't fit ${srpms[0]}: ${without}"
    exit 0
fi

cp "${patch}" "${top}/rpm/SOURCES/pinniped.patch"
sed -i '0,/^Source0*:/s//Patch9445: pinniped.patch\n&/' "${spec}"
grep -q '^Patch9445:' "${spec}" || { echo "No Source line in ${package}.spec to add the patch at" >&2; exit 1; }
if [[ -n "${prep}" ]]; then
    PREP="${prep}" awk '!done && /^%(generate_buildrequires|conf|build)([[:space:]]|$)/ { print ENVIRON["PREP"] "\n"; done = 1 } { print }' \
        "${spec}" > "${spec}.prep"
    mv "${spec}.prep" "${spec}"
    grep -qxF -- "${prep}" "${spec}" || { echo "No section after %prep in ${package}.spec" >&2; exit 1; }
fi
# However the spec applies its patches, this one has to be in the source.
rpmbuild -bp "${rpm_args[@]}" "${spec}"
grep -rqs --include="${proof_file}" -- "${proof_text}" "${top}/rpm/BUILD" \
    || { echo "The spec didn't apply $(basename "${patch}")" >&2; exit 1; }
rpmbuild -bb --nocheck "${rpm_args[@]}" "${spec}"

rpms=("${top}"/rpm/RPMS/*/"${package}"-[0-9]*.pinniped1.*.rpm)
[[ ${#rpms[@]} == 1 && -f "${rpms[0]}" ]] || { echo "No rebuilt ${package}" >&2; exit 1; }
cp "${rpms[0]}" /out/
ls -l /out
