#!/usr/bin/env bash
# Homebrew for every Pinniped OS image, Universal Blue style.
#
# Homebrew's Linux prefix is /home/linuxbrew/.linuxbrew, and /home is
# /var/home on bootc, which an image can't ship content in. So the image
# carries a ready prefix under /usr/share/homebrew, and pinniped-brew-setup
# copies it into place on first boot (see pinniped-brew-setup.service).
# After that, brew updates itself; the copy in the image is only the seed.
#
# The seed is pinned to one Homebrew release and built so that two builds of
# the same pin give the same files, mtimes included. Otherwise every daily
# image carries a new copy of it, and every update downloads it again.
set -euo pipefail

# Renovate bumps the release and its commit together (renovate.json).
brew_version=7.0.19
brew_commit=b8443ca5951c6e793802490f83ebfab3c45aa338

seed=/usr/share/homebrew/.linuxbrew
repo=${seed}/Homebrew
rm -rf "${seed}"
mkdir -p "${seed}"

# No background maintenance: it writes commit-graphs while the build goes
# on, and has left a half-written one in the image.
brew_git() {
    git -C "${repo}" -c gc.auto=0 -c maintenance.auto=false \
        -c fetch.writeCommitGraph=false "$@"
}

git init --quiet --initial-branch=stable "${repo}"
brew_git remote add origin https://github.com/Homebrew/brew
# Only the pinned tag, since other branches and tags move every day. A
# blobless fetch keeps the full history (so `brew --version` and
# `brew update` work) at about half the size.
brew_git fetch --quiet --no-tags --filter=blob:none origin \
    "+refs/tags/${brew_version}:refs/tags/${brew_version}"
fetched=$(brew_git rev-parse "refs/tags/${brew_version}^{commit}")
if [[ "${fetched}" != "${brew_commit}" ]]; then
    echo "Homebrew ${brew_version} is ${fetched}, not the pinned ${brew_commit}" >&2
    exit 1
fi

# The branches `brew update` expects: main tracking origin's default branch,
# and stable, checked out, which it moves from release to release.
brew_git update-ref refs/remotes/origin/main "${brew_commit}"
brew_git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
brew_git branch --quiet --track main origin/main
brew_git checkout --quiet -B stable "${brew_commit}"

# Pack the objects again here, on one thread, into one promisor pack: the
# history without file contents, plus the files of the pinned release. The
# packs GitHub sends needn't be the same bytes from one fetch to the next.
# The paths in the list are what let pack-objects find good deltas.
packed=${repo}/.git/seed-pack
mkdir "${packed}"
{
    brew_git rev-list --objects --filter=blob:none "refs/tags/${brew_version}"
    brew_git ls-tree -r --format='%(objecttype) %(objectname) %(path)' "${brew_commit}" |
        sed -n 's/^blob //p'
} > "${packed}/objects"
hash=$(GIT_NO_LAZY_FETCH=1 brew_git -c pack.threads=1 pack-objects --quiet \
    --no-reuse-delta --no-reuse-object "${packed}/pack" < "${packed}/objects")
rm -rf "${repo}/.git/objects"
mkdir -p "${repo}/.git/objects/info" "${repo}/.git/objects/pack"
mv "${packed}/pack-${hash}".* "${repo}/.git/objects/pack/"
# Marks a partial clone's pack: what it refers to and lacks is on the remote.
touch "${repo}/.git/objects/pack/pack-${hash}.promisor"
rm -rf "${packed}"

# Reflogs hold the time of the build, and the index of a checkout holds
# inode numbers and ctimes. read-tree writes an index without them; git
# fills them in the first time it looks at the files.
rm -rf "${repo}/.git/logs" "${repo}/.git/FETCH_HEAD" "${repo}/.git/index"
brew_git read-tree HEAD

# The same layout Homebrew's own installer makes.
for dir in bin etc include lib sbin share opt var/homebrew/linked \
    share/zsh/site-functions Cellar Caskroom Frameworks; do
    mkdir -p "${seed}/${dir}"
done
ln -s ../Homebrew/bin/brew "${seed}/bin/brew"

# Every file and directory gets the release commit's time. Last, so nothing
# writes to the seed afterwards.
released=$(brew_git log -1 --format=%ct HEAD)
find /usr/share/homebrew -exec touch --no-dereference --date="@${released}" {} +

echo "Homebrew seed: ${brew_version} (${brew_commit})"

# The bring-up toolbox (toolbox/bringup) has no systemd: it only wants the
# seed, and its profile.d script runs brew-setup on the first login.
if [[ "${BREW_SEED_ONLY:-}" != 1 ]]; then
    systemctl enable pinniped-brew-setup.service
fi
