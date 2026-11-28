#!/usr/bin/env bash
# Every glibc locale, so LANG can follow whatever language the user picks,
# including Android's when Selkie passes it into a -droidc guest
# (droidc-dev/Selkie#170). fedora-bootc ships only C.UTF-8 and en_US, so
# any other LANG falls back to C.UTF-8. These are locale definitions, not
# app translations.
set -euo pipefail

echo "Locales in the base image: $(locale -a | wc -l)"
dnf -y install glibc-all-langpacks
echo "Locales now: $(locale -a | wc -l)"
