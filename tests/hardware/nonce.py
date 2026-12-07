"""The test side of the per-run nonce line (see docs/hardware-testing.md).

The image side, a unit that prints the line, is not written yet. This file
makes nonces, builds the kernel argument that hands one to the image, and
checks captured console text for the line.

The line, at most 79 characters so it fits one row of an 80-column tty1:

  PINNIPED-NONCE1 n=<32 hex> s=<cmdline|boot> i=<first 16 hex of the image digest>
"""

import re
import secrets
from dataclasses import dataclass, field

CMDLINE_KEY = "pinniped.nonce"
CHANNELS = ("serial", "kmsg", "tty1")
LINE_RE = re.compile(
    r"PINNIPED-NONCE1 n=([0-9a-f]{32}) s=(cmdline|boot) i=([0-9a-f]{16})(?![0-9a-f])"
)


def generate() -> str:
    """A fresh 128-bit nonce for one run."""
    return secrets.token_hex(16)


def cmdline_arg(nonce: str) -> str:
    """The kernel argument that hands the nonce to the image."""
    if not re.fullmatch(r"[0-9a-f]{32}", nonce):
        raise ValueError("a nonce is 32 lower-case hex digits")
    return f"{CMDLINE_KEY}={nonce}"


def line(nonce: str, source: str, image_digest: str) -> str:
    """The line the image prints. Here for tests and as the reference."""
    text = f"PINNIPED-NONCE1 n={nonce} s={source} i={image_digest.split(':', 1)[1][:16]}"
    assert LINE_RE.fullmatch(text) and len(text) <= 79, text
    return text


@dataclass
class Check:
    nonce: str | None = None
    seen_on: list[str] = field(default_factory=list)
    problems: list[str] = field(default_factory=list)

    @property
    def ok(self) -> bool:
        return not self.problems and bool(self.seen_on)


def check(captures: dict[str, str], image_digest: str, expected: str | None = None,
          required=(), used=()) -> Check:
    """Check console captures from one boot for the nonce line.

    captures: channel ("serial", "kmsg", "tty1") to the text read there,
      covering this boot only.
    image_digest: the digest under test, "sha256:<hex>".
    expected: the nonce the test put on the kernel command line, or None
      when the unit can't take one and prints its boot id instead.
    required: channels that must show the line (the catalogue's
      nonce_channels, or fewer).
    used: nonces already in the ledger. A boot-id nonce must be new.
    """
    result = Check()
    prefix = image_digest.split(":", 1)[1][:16]
    found = {}
    for channel, text in captures.items():
        if channel not in CHANNELS:
            result.problems.append(f"{channel}: unknown channel")
            continue
        hits = sorted(set(LINE_RE.findall(text or "")))
        if not hits:
            continue
        if len(hits) > 1:
            result.problems.append(f"{channel}: {len(hits)} different nonce lines; the capture covers more than one boot")
            continue
        nonce, source, image = hits[0]
        if image != prefix:
            result.problems.append(f"{channel}: image {image} is not {prefix}; it booted another deployment")
            continue
        if expected is not None:
            if source != "cmdline" or nonce != expected:
                result.problems.append(f"{channel}: nonce {nonce} ({source}) is not the one this run passed")
                continue
        elif nonce in used:
            result.problems.append(f"{channel}: nonce {nonce} was seen in an earlier run")
            continue
        found[channel] = nonce

    if len(set(found.values())) > 1:
        result.problems.append(f"channels disagree on the nonce: {found}")
    for channel in required:
        if channel not in found:
            result.problems.append(f"{channel}: no valid nonce line")
    result.seen_on = [c for c in CHANNELS if c in found]
    if found:
        result.nonce = next(iter(found.values()))
    return result
