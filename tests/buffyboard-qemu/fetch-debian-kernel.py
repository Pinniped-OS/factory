"""Print the URLs of the newest Debian testing amd64 kernel binary and modules
packages, one per line (test helper). The linux-image package only depends on
these two."""
import lzma
import re
import sys
import urllib.request

base = "https://deb.debian.org/debian/"
data = lzma.decompress(urllib.request.urlopen(base + "dists/testing/main/binary-amd64/Packages.xz").read()).decode()
files = {}
for stanza in data.split("\n\n"):
    name = re.search(r"^Package: (.*)$", stanza, re.M)
    path = re.search(r"^Filename: (.*)$", stanza, re.M)
    if name and path:
        files[name.group(1)] = path.group(1)
versions = []
for name in files:
    m = re.fullmatch(r"linux-image-(\d+(?:\.\d+)*\+deb\d+)-amd64", name)
    if m:
        versions.append((tuple(int(x) for x in re.findall(r"\d+", m.group(1))), m.group(1)))
if not versions:
    sys.exit("no kernel found")
ver = max(versions)[1]
for kind in ("binary", "modules"):
    print(base + files[f"linux-{kind}-{ver}-amd64"])
