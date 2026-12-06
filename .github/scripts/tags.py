#!/usr/bin/env python3
"""The factory's tag scheme, in one place (docs/tags.md).

matrix.py and catalog.py both name tags through this module, so CI, the
catalog and the docs can't drift apart. test_tags.py checks the rules.

Every published image gets four tags:

  <image>:<release>[-<platform>]          the release tag:  harbor:45, monk:45-droidc
  <image>:<release>[-<platform>]-<date>   the dated tag:    harbor:45-20261129
  <image>:<base>[-<platform>]             the base alias:   harbor:fedora, monk:fedora-droidc
  <image>:<release>[-<platform>]-testing  the testing tag:  harbor:45-testing, hooded:45-sdm845-testing

Builds publish to the testing tag and the dated tag. Promotion (factory#31,
promote.py) then points the release tag and the alias, the stable tags, at
the same index.

<release> is the base's own word for its release, as its registry tags it:
Fedora's number (45), Debian's codename (forky), CentOS Stream's
streamN. The words of different bases never look alike, so a tag names its
base without a prefix and every Fedora tag published before this scheme
keeps its meaning. The alias follows whichever release of that base the
factory builds now, for clients that want "the current Fedora Monk" without
knowing the number. Architecture is never in a tag: each tag is a
multi-arch index.
"""

import re

# Base family -> pattern its release word must match. A new base adds a line
# here (and a test), so no base can pick a word another base could use.
RELEASES = {
    # Fedora releases are numbers. Rawhide is a moving target, not a release.
    "fedora": re.compile(r"[1-9][0-9]*"),
    # Debian codenames (trixie, forky, duke). Never the version number, which
    # would read as a Fedora release and only exists once the suite is out.
    "debian": re.compile(r"[a-z]{3,}"),
    # CentOS Stream, as quay.io/centos-bootc/centos-bootc tags it.
    "centos": re.compile(r"stream[1-9][0-9]*"),
}

# Overlay suffixes: lowercase words, at least one letter, so a suffix never
# reads as a date or a release.
OVERLAY = re.compile(r"[a-z][a-z0-9]*")
DATE = re.compile(r"[0-9]{8}")

# Channels a build is published to before promotion (factory#31). The
# channel goes after the whole release tag, so it always names the release
# and with it the base: harbor:45-testing is Fedora 45, never Debian's own
# testing suite. Stable has no word: it is the release tag itself, so
# installed systems never have to rebase.
CHANNELS = {"testing"}

# Words a release may not take, because they already mean something else in
# a tag: a base name (the alias) or a channel name (factory#31).
RESERVED = set(RELEASES) | CHANNELS | {"latest", "testing", "stable", "next", "spike"}


class TagError(ValueError):
    pass


def check(base: str, release: str, overlay: str = "") -> None:
    """Raise TagError unless base, release and overlay make valid tags."""
    if base not in RELEASES:
        raise TagError(f"unknown base {base!r}; known: {sorted(RELEASES)}")
    if not RELEASES[base].fullmatch(release):
        raise TagError(f"{release!r} is not a {base} release word ({RELEASES[base].pattern})")
    if release in RESERVED:
        raise TagError(f"{release!r} is reserved and can't be a release word")
    for other, pattern in RELEASES.items():
        if other != base and pattern.fullmatch(release):
            raise TagError(f"{release!r} would also read as a {other} release")
    if overlay:
        if not OVERLAY.fullmatch(overlay):
            raise TagError(f"overlay {overlay!r} must be a lowercase word ({OVERLAY.pattern})")
        if overlay in RESERVED:
            raise TagError(f"overlay {overlay!r} is reserved")


def _suffix(word: str, overlay: str) -> str:
    return f"{word}-{overlay}" if overlay else word


def release_tag(base: str, release: str, overlay: str = "") -> str:
    """The tag clients pin to: harbor:45, monk:45-droidc, monk:forky."""
    check(base, release, overlay)
    return _suffix(release, overlay)


def alias_tag(base: str, release: str, overlay: str = "") -> str:
    """The base alias that follows the current release: harbor:fedora."""
    check(base, release, overlay)
    return _suffix(base, overlay)


def channel_tag(tag: str, channel: str) -> str:
    """A channel's twin of a release tag: harbor:45-testing, hooded:45-sdm845-testing.

    Only release tags get channel twins. Aliases don't: a base alias already
    moves on its own, and a channel tag must name its release.
    """
    if channel not in CHANNELS:
        raise TagError(f"unknown channel {channel!r}; known: {sorted(CHANNELS)}")
    words = tag.split("-")
    if not words[0] or len(words) > 2 or any(w in RESERVED for w in words) or any(DATE.fullmatch(w) for w in words[1:]):
        raise TagError(f"{tag!r} is not a release tag")
    return f"{tag}-{channel}"


def testing_tag(base: str, release: str, overlay: str = "") -> str:
    """The tag builds are published to before promotion: harbor:45-testing."""
    return channel_tag(release_tag(base, release, overlay), "testing")


def dated_tag(tag: str, date: str) -> str:
    """The tag kept for one build: harbor:45-20261129."""
    if not DATE.fullmatch(date):
        raise TagError(f"date {date!r} must be YYYYMMDD")
    return f"{tag}-{date}"
