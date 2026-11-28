#!/usr/bin/env bash
# Install Claude Code from its official npm package at build time.
#
# The package's postinstall copies the native binary for this architecture
# (linux-arm64 or linux-x64) over bin/claude.exe, so `claude` runs without
# Node staying resident. --prefix /usr puts it under /usr/lib/node_modules
# with /usr/bin/claude, inside the read-only image: on Fedora bootc,
# /usr/local is a link into /var and would not update with the image.
#
# CLAUDE_CODE_CHANNEL is the npm dist-tag: stable (default) or latest.
# No account, token or setting is baked in: the tester signs in inside the
# session, and the sign-in lives in their home directory.
set -euo pipefail

channel="${CLAUDE_CODE_CHANNEL:-stable}"
cache="$(mktemp -d)"
# A throwaway HOME, so neither npm nor claude leaves files in /var/roothome.
HOME="$(mktemp -d)"
export HOME

npm install --global --prefix /usr --cache "${cache}" --no-fund --no-audit \
    "@anthropic-ai/claude-code@${channel}"
rm -rf "${cache}"

# Fail the build if the native binary didn't land.
version="$(/usr/bin/claude --version)"
echo "Installed: ${version}"

mkdir -p /usr/share/pinniped-os
printf '%s\n' "${version}" > /usr/share/pinniped-os/claude-code-version

rm -rf "${HOME}"
