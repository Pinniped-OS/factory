#!/usr/bin/env bash
# Homebrew for every Pinniped OS image, Universal Blue style.
#
# Homebrew's Linux prefix is /home/linuxbrew/.linuxbrew, and /home is
# /var/home on bootc, which an image can't ship content in. So the image
# carries a ready prefix under /usr/share/homebrew, and pinniped-brew-setup
# copies it into place on first boot (see pinniped-brew-setup.service).
# After that, brew updates itself; the copy in the image is only the seed.
set -euo pipefail

seed=/usr/share/homebrew/.linuxbrew
rm -rf "${seed}"
mkdir -p "${seed}"

# A blobless clone keeps the full history (so `brew --version` and
# `brew update` work) at about half the size of a full one.
git clone --quiet --filter=blob:none https://github.com/Homebrew/brew "${seed}/Homebrew"

# The same layout Homebrew's own installer makes.
for dir in bin etc include lib sbin share opt var/homebrew/linked \
    share/zsh/site-functions Cellar Caskroom Frameworks; do
    mkdir -p "${seed}/${dir}"
done
ln -s ../Homebrew/bin/brew "${seed}/bin/brew"

echo "Homebrew seed: $(git -C "${seed}/Homebrew" describe --tags --abbrev=0)"

# The bring-up toolbox (toolbox/bringup) has no systemd: it only wants the
# seed, and its profile.d script runs brew-setup on the first login.
if [[ "${BREW_SEED_ONLY:-}" != 1 ]]; then
    systemctl enable pinniped-brew-setup.service
fi
