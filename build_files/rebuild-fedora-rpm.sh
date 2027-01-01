#!/usr/bin/env bash
# Rebuild one of Fedora's packages with a change of ours, for a variant's
# build_files/<variant>/<package>/build.sh. Runs in a stage of its own
# (variant-packages in the Containerfile), on top of the finished variant, so
# none of the build tools reach the image. Leaves the RPM in /out.
#
#   rebuild-fedora-rpm.sh PACKAGE [OPTION VALUE]...
#
#   --patch FILE     Apply this patch. When it no longer fits, the variant must
#                    still build: it keeps Fedora's package, and the build log
#                    warns. Anything else that goes wrong fails.
#   --adds TEXT      With --patch: something it adds to the source, to prove that
#                    the spec applied it
#   --without TEXT   With --patch: what the variant lacks without it
#   --prep COMMAND   Run this in the source at the end of %prep, for what a
#                    patch can't reach because the spec unpacks it later
#   --requires NAME  Build with this package too, for a feature that is only
#                    built when it is there
#   --links LIBRARY  Fail unless the rebuilt package needs this library
set -euo pipefail

package=$1
shift
patch="" adds="" without="" prep="" requires="" links=""
while (($#)); do
    case "$1" in
        --patch) patch=$(realpath "$2") ;;
        --adds | --without | --prep | --requires | --links) printf -v "${1#--}" %s "$2" ;;
        *) echo "Unknown option $1" >&2; exit 2 ;;
    esac
    shift 2
done
if [[ -n "${patch}" && ( -z "${adds}" || -z "${without}" ) ]]; then
    echo "--patch needs --adds and --without" >&2
    exit 2
fi

top=$(mktemp -d "/var/tmp/${package}.XXXXXX")
srpm=$(rpm -q --qf '%{SOURCERPM}' "${package}")

dnf -y install dnf5-plugins rpm-build patch ${requires:+"${requires}"}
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

if [[ -n "${patch}" ]]; then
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
fi
if [[ -n "${prep}" ]]; then
    PREP="${prep}" awk '!done && /^%(generate_buildrequires|conf|build)([[:space:]]|$)/ { print ENVIRON["PREP"] "\n"; done = 1 } { print }' \
        "${spec}" > "${spec}.prep"
    mv "${spec}.prep" "${spec}"
    grep -qxF -- "${prep}" "${spec}" || { echo "No section after %prep in ${package}.spec" >&2; exit 1; }
fi
if [[ -n "${patch}" ]]; then
    # However the spec applies its patches, this one has to be in the source.
    rpmbuild -bp "${rpm_args[@]}" "${spec}"
    grep -rqsF -- "${adds}" "${top}/rpm/BUILD" \
        || { echo "The spec didn't apply $(basename "${patch}")" >&2; exit 1; }
fi
rpmbuild -bb --nocheck "${rpm_args[@]}" "${spec}"

rpms=("${top}"/rpm/RPMS/*/"${package}"-[0-9]*.pinniped1.*.rpm)
[[ ${#rpms[@]} == 1 && -f "${rpms[0]}" ]] || { echo "No rebuilt ${package}" >&2; exit 1; }
if [[ -n "${links}" ]]; then
    rpm -qp --requires "${rpms[0]}" | grep -F -- "${links}" \
        || { echo "The rebuilt ${package} doesn't use ${links}" >&2; exit 1; }
fi
cp "${rpms[0]}" /out/
ls -l /out
