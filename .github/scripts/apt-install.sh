#!/usr/bin/env bash
# Install Ubuntu packages on a GitHub-hosted runner without tripping over the
# third-party apt repositories the runner image ships (Microsoft, Docker, ...).
#
#   .github/scripts/apt-install.sh [--no-update] [apt-get install options] PACKAGE...
#
# Everything CI installs comes from Ubuntu's own archive, so before
# "apt-get update" this deletes every source in /etc/apt/sources.list.d that
# does not point at ubuntu.com or the runner's Ubuntu mirror list. A third-party
# mirror that answers 403 (packages.microsoft.com did, in run 49209550943)
# can't fail the step any more. "update" and "install" each retry a few times
# for transient network errors and then fail: if Ubuntu's archive can't be
# fetched or a package can't be installed, the step fails.
#
# --no-update skips the cleanup and the update, for a second install in a step
# that already ran this script. Other options go to "apt-get install" as is.
#
# Test hooks (.github/scripts/test_apt_install.py): SUDO (default "sudo"),
# APT_GET (default "apt-get"), APT_SOURCES_DIR, APT_RETRY_DELAY (seconds).
set -euo pipefail

sudo_cmd="${SUDO-sudo}"
apt_get="${APT_GET:-apt-get}"
sources_dir="${APT_SOURCES_DIR:-/etc/apt/sources.list.d}"
delay="${APT_RETRY_DELAY:-5}"
attempts=3
update=1
args=()
for arg in "$@"; do
  if [[ "${arg}" == --no-update ]]; then update=0; else args+=("${arg}"); fi
done
if [[ ${#args[@]} -eq 0 ]]; then
  echo "usage: ${0##*/} [--no-update] [apt-get install options] PACKAGE..." >&2
  exit 2
fi

run_apt() {
  # shellcheck disable=SC2086 # SUDO is empty or one word
  ${sudo_cmd} "${apt_get}" -q -o Acquire::Retries=3 "$@"
}

retry() {
  local attempt=1
  until "$@"; do
    if [[ ${attempt} -ge ${attempts} ]]; then
      echo "::error::'$*' failed after ${attempts} attempts" >&2
      return 1
    fi
    echo "::warning::'$*' failed (attempt ${attempt}/${attempts}); retrying in $((delay * attempt))s" >&2
    sleep $((delay * attempt))
    attempt=$((attempt + 1))
  done
}

# A source belongs to Ubuntu when it names an ubuntu.com host or the runner's
# mirror list (mirror+file:/etc/apt/apt-mirrors.txt).
ubuntu_source='(//|[[:space:]])([a-z0-9-]+\.)*ubuntu\.com(/|[[:space:]]|$)|mirror\+file:'

drop_third_party_sources() {
  local file
  [[ -d "${sources_dir}" ]] || return 0
  for file in "${sources_dir}"/*.list "${sources_dir}"/*.sources; do
    [[ -f "${file}" ]] || continue
    if ! grep -Eqi "${ubuntu_source}" "${file}"; then
      echo "Dropping third-party apt source ${file}"
      ${sudo_cmd} rm -f -- "${file}"
    fi
  done
}

if [[ ${update} -eq 1 ]]; then
  drop_third_party_sources
  retry run_apt update
fi
retry run_apt install -y "${args[@]}"
