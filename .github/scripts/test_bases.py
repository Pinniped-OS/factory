"""Tests for a second base in images.toml (factory#147).

Run from the repo root:
  python3 -m unittest discover -s .github/scripts -p test_bases.py

The Fedora images' matrix, tags and catalog must not change because a
Debian base exists. Two checks prove it:

- Snapshot: testdata/images-fedora-only.toml is images.toml from before the
  Debian base, and testdata/fedora-outputs.json is what the scripts made
  from it then. Today's scripts must make exactly the same from it.
- Isolation: today's images.toml with every non-Fedora part taken out must
  give the Fedora entries exactly what the full file gives them.
"""

import contextlib
import io
import json
import subprocess
import sys
import tempfile
import tomllib
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / ".github/scripts"
DATA = SCRIPTS / "testdata"
sys.path.insert(0, str(SCRIPTS))

import build_failures  # noqa: E402
import catalog  # noqa: E402
import images  # noqa: E402
import prune_images  # noqa: E402


def run_matrix(text):
    with tempfile.NamedTemporaryFile(mode="w", suffix=".toml") as f:
        f.write(text)
        f.flush()
        result = subprocess.run(
            ["python3", str(SCRIPTS / "matrix.py"), f.name], cwd=ROOT, text=True, capture_output=True
        )
    return result


def outputs(text):
    """Everything a Fedora entry could change, as the snapshot records it."""
    result = run_matrix(text)
    if result.returncode != 0:
        raise AssertionError(result.stderr)
    lines = dict(line.split("=", 1) for line in result.stdout.splitlines())
    cat = catalog.build(tomllib.loads(text), {}, None)
    cat.pop("generated")
    with tempfile.NamedTemporaryFile(mode="w", suffix=".toml") as f:
        f.write(text)
        f.flush()
        known = sorted(build_failures.known_refs(f.name))
        with contextlib.redirect_stdout(io.StringIO()):
            pkgs = prune_images.packages(f.name)
    return {
        "matrix": {k: json.loads(v) for k, v in lines.items()},
        "catalog": cat,
        "known_refs": known,
        "packages": {k: [v[0], sorted(v[1]), sorted(v[2])] for k, v in pkgs.items()},
    }


def fedora_only(text):
    """images.toml without [bases.*] and without entries on another base."""
    data = tomllib.loads(text)
    default = data["defaults"]["base"]
    keep = {n for n, e in data["images"].items() if e.get("base", default) == default}
    out, skip = [], False
    for line in text.splitlines(keepends=True):
        stripped = line.strip()
        if stripped.startswith("[") and not stripped.startswith("[["):
            name = stripped.strip("[]")
            if name.startswith("bases."):
                skip = True
            elif name.startswith("images."):
                skip = name.removeprefix("images.") not in keep
            else:
                skip = False
        if not skip:
            out.append(line)
    return "".join(out)


class FedoraUnchanged(unittest.TestCase):
    def test_snapshot_from_before_the_debian_base(self):
        before = json.loads((DATA / "fedora-outputs.json").read_text())
        after = outputs((DATA / "images-fedora-only.toml").read_text())
        # The only new outputs are the Debian lane's, empty for a Fedora-only file.
        self.assertEqual(after["matrix"].pop("debian"), {"include": []})
        self.assertEqual(after["matrix"].pop("debian_merge"), {"include": []})
        for key in ("matrix", "catalog", "known_refs", "packages"):
            with self.subTest(key=key):
                self.assertEqual(after[key], before[key])
        # Key order too: GitHub shows matrix values in this order in job names.
        for line in ("build", "merge"):
            self.assertEqual(
                [list(e) for e in after["matrix"][line]["include"]],
                [list(e) for e in before["matrix"][line]["include"]],
            )

    def test_debian_entries_dont_touch_fedora_ones(self):
        text = (ROOT / "images.toml").read_text()
        stripped = fedora_only(text)
        self.assertNotIn("\n[bases.", stripped)
        self.assertNotIn("\n[images.monk-debian]", stripped)
        self.assertNotIn("\n[images.weddell]", stripped)
        full, alone = outputs(text), outputs(stripped)
        for line in ("build", "merge"):
            with self.subTest(line=line):
                fedora = [e for e in full["matrix"][line]["include"] if e["base"] == "fedora"]
                self.assertEqual(fedora, alone["matrix"][line]["include"])
        in_catalog = [i for i in full["catalog"]["images"] if i["base"] == "fedora"]
        self.assertEqual(in_catalog, alone["catalog"]["images"])
        # A Debian entry may add its own tags to a repository Fedora entries
        # share (monk:forky-droidc), and changes none of theirs.
        words = (tomllib.loads(text)["bases"]["debian"]["release"], "debian")
        fedora_tags = {k: [v[0]] + [[t for t in tags if not t.startswith(words)] for tags in v[1:]]
                       for k, v in full["packages"].items() if k in alone["packages"]}
        self.assertEqual(fedora_tags, alone["packages"])
        self.assertTrue(set(alone["known_refs"]) <= set(full["known_refs"]))
        for entry in full["matrix"]["build"]["include"] + full["matrix"]["merge"]["include"]:
            if entry["base"] != "fedora":
                self.assertEqual(entry["overlay"], "droidc", entry["id"])


class DebianLane(unittest.TestCase):
    def setUp(self):
        self.text = (ROOT / "images.toml").read_text()
        self.data = tomllib.loads(self.text)

    def debian(self, text=None):
        result = run_matrix(text or self.text)
        self.assertEqual(result.returncode, 0, result.stderr)
        line = [ln for ln in result.stdout.splitlines() if ln.startswith("debian=")][0]
        return json.loads(line.removeprefix("debian="))["include"]

    def test_monk_on_forky(self):
        entries = self.debian()
        monk = [e for e in entries if e["id"] == "monk-debian"]
        self.assertEqual({e["arch"] for e in monk}, {"x86_64", "aarch64"})
        base = self.data["bases"]["debian"]
        for e in monk:
            self.assertEqual((e["image"], e["tag"], e["alias"]), ("monk", "forky", "debian"))
            self.assertEqual(e["release"], "forky")
            self.assertEqual(e["base_image"], base["base_image"])
            self.assertEqual(e["base_digest"], "@" + base["base_digest"])
            self.assertEqual(e["containerfile"], "debian/Containerfile")
            self.assertFalse(e["publish"])
            self.assertTrue(e["experimental"])
            self.assertEqual(e["cache"], f"debian-forky-{e['arch']}")
        self.assertEqual({e["deb_arch"] for e in monk}, {"amd64", "arm64"})

    def test_debian_never_inherits_the_fedora_base(self):
        defaults = self.data["defaults"]
        for name, cfg in images.entries(self.data):
            if cfg["base"] != "debian":
                continue
            self.assertNotIn("base_mirror", cfg, name)
            self.assertNotEqual(cfg["base_digest"], defaults["base_digest"])
            self.assertNotEqual(cfg["base_image"], defaults["base_image"])

    def test_not_in_the_catalog_while_unpublished(self):
        cat = catalog.build(self.data, {}, None)
        self.assertEqual([i["ref"] for i in cat["images"] if i["base"] == "debian"],
                         ["ghcr.io/pinniped-os/weddell:forky", "ghcr.io/pinniped-os/monk:forky-droidc",
                          "ghcr.io/pinniped-os/weddell:forky-droidc", "ghcr.io/pinniped-os/baikal:forky-droidc"])

    def test_experimental_reaches_the_catalog_when_published(self):
        data = tomllib.loads(self.text)
        data["images"]["monk-debian"]["publish"] = True
        entry = [i for i in catalog.build(data, {}, None)["images"] if i["id"] == "monk-debian"][0]
        self.assertTrue(entry["experimental"])
        self.assertEqual((entry["ref"], entry["aliases"]), ("ghcr.io/pinniped-os/monk:forky", ["debian"]))
        self.assertEqual({i["id"] for i in catalog.build(self.data, {}, None)["images"] if "experimental" in i},
                         {"leopard-droidc", "monk-debian-droidc", "weddell", "weddell-droidc", "baikal-droidc", "caspian",
                          "caspian-droidc"})

    def assertRejected(self, text, message):
        result = run_matrix(text)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(message, result.stderr)

    def test_monk_on_debian_doesnt_publish_from_build_yml(self):
        text = self.text.replace('experimental = true\npublish = false', 'experimental = true\npublish = true', 1)
        self.assertNotEqual(text, self.text)
        self.assertRejected(text, "monk-debian: build.yml doesn't publish monk on Debian yet")

    def test_published_bootable_images_get_their_own_merge_line(self):
        lines = dict(ln.split("=", 1) for ln in run_matrix(self.text).stdout.splitlines())
        self.assertEqual(list(lines), ["build", "merge", "debian", "debian_merge"])
        rows = json.loads(lines["debian_merge"])["include"]
        self.assertEqual([(e["id"], e["image"], e["tag"], e["alias"], e["arches"]) for e in rows],
                         [("weddell", "weddell", "forky", "debian", "x86_64 aarch64")])
        # The Fedora publish job never sees it.
        self.assertNotIn("weddell", {e["id"] for e in json.loads(lines["merge"])["include"]})
        text = self.text.replace('boot_unit = "lightdm.service"\nexperimental = true\n',
                                 'boot_unit = "lightdm.service"\nexperimental = true\npublish = false\n')
        self.assertNotEqual(text, self.text)
        lines = dict(ln.split("=", 1) for ln in run_matrix(text).stdout.splitlines())
        self.assertEqual(json.loads(lines["debian_merge"])["include"], [])

    def test_arches_per_base(self):
        text = self.text.replace('arches = ["x86_64", "aarch64"]\nexperimental', 'arches = ["armv7"]\nexperimental', 1)
        self.assertEqual(self.debian(text)[0]["platform"], "linux/arm/v7")
        text = self.text.replace('arches = ["x86_64", "aarch64"]\n\n[images.monk]',
                                 'arches = ["x86_64", "aarch64", "armv7"]\n\n[images.monk]')
        self.assertNotEqual(text, self.text)
        self.assertRejected(text, "fedora doesn't build ['armv7']")

    def test_apt_snapshot(self):
        # Monk follows forky; Weddell is held at the date Kepler chose
        # (factory#179).
        self.assertEqual({(e["id"], e["apt_snapshot"]) for e in self.debian()},
                         {("monk-debian", ""), ("weddell", "20261203T000000Z")})
        self.assertRejected(self.text.replace("20261203T000000Z", "2026-12-03"), "apt_snapshot must look like")
        self.assertRejected(self.text.replace('[images.monk]\n', '[images.monk]\napt_snapshot = "20261203T000000Z"\n'),
                            "apt_snapshot is for the Debian base only")

    def test_weddell_on_forky(self):
        weddell = [e for e in self.debian() if e["id"] == "weddell"]
        self.assertEqual({e["arch"] for e in weddell}, {"x86_64", "aarch64"})
        for e in weddell:
            self.assertEqual((e["image"], e["tag"], e["alias"]), ("weddell", "forky", "debian"))
            self.assertEqual((e["pretty_name"], e["boot_unit"]), ("Weddell", "lightdm.service"))
            self.assertTrue(e["publish"])

    def test_weddell_droidc_is_built_with_the_other_droidc_images(self):
        lines = dict(ln.split("=", 1) for ln in run_matrix(self.text).stdout.splitlines())
        rows = [e for e in json.loads(lines["build"])["include"] if e["base"] == "debian"]
        self.assertEqual({(e["id"], e["arch"]) for e in rows},
                         {("weddell-droidc", "x86_64"), ("weddell-droidc", "aarch64"),
                          ("monk-debian-droidc", "x86_64"), ("monk-debian-droidc", "aarch64"),
                          ("monk-debian-droidc", "armv7"),
                          ("baikal-droidc", "x86_64"), ("baikal-droidc", "aarch64"),
                          ("baikal-droidc", "armv7")})
        sessions = {"monk-debian-droidc": ("monk", "none"), "weddell-droidc": ("weddell", "wayland"),
                    "baikal-droidc": ("baikal", "wayland")}
        for e in rows:
            self.assertEqual((e["tag"], e["alias"]), ("forky-droidc", "debian-droidc"))
            self.assertEqual(e["containerfile"], "debian/Containerfile")
            self.assertEqual((e["image"], e["session"]), sessions[e["id"]])
            # Weddell follows a snapshot for Lomiri; Monk and Baikal follow the suite.
            self.assertEqual(e["apt_snapshot"], "20261203T000000Z" if e["id"] == "weddell-droidc" else "")
            self.assertTrue(e["publish"])
        merged = {e["id"] for e in json.loads(lines["merge"])["include"]}
        self.assertLessEqual({"monk-debian-droidc", "baikal-droidc"}, merged)
        # 32-bit ARM builds and runs on the arm64 runner, not under emulation.
        armv7 = [e for e in rows if e["arch"] == "armv7"]
        self.assertEqual({(e["id"], e["platform"], e["runner"]) for e in armv7},
                         {("monk-debian-droidc", "linux/arm/v7", "ubuntu-24.04-arm"),
                          ("baikal-droidc", "linux/arm/v7", "ubuntu-24.04-arm")})
        self.assertIn("weddell-droidc", {e["id"] for e in json.loads(lines["merge"])["include"]})
        self.assertNotIn("weddell-droidc", {e["id"] for e in self.debian()})
        text = self.text.replace('repo = "weddell"\nbase = "debian"\nplatform = "droidc"',
                                 'repo = "weddell"\nbase = "debian"\nplatform = "sdm845"')
        weddell = text.index("[images.weddell-droidc]")
        text = text[:weddell] + text[weddell:].replace('session = "wayland"\n', "", 1)
        self.assertRejected(text, "no sdm845 overlay")

    def test_an_image_needs_its_own_install_script(self):
        self.assertRejected(self.text.replace('[images.weddell]\n', '[images.leptonychotes]\n'),
                            "no build_files/leptonychotes/install.sh")

    def test_a_graphical_image_names_its_login_screen(self):
        self.assertRejected(self.text.replace('boot_unit = "lightdm.service"\n', ''), "needs boot_unit")

    def test_unknown_base(self):
        self.assertRejected(self.text.replace('base = "debian"', 'base = "centos"'), "base 'centos' has no [bases.centos]")

    def test_default_base_cant_have_a_bases_table(self):
        self.assertRejected(self.text.replace("[bases.debian]", "[bases.fedora]"), "repeats the default base")

    def test_bases_hold_only_base_settings(self):
        self.assertRejected(
            self.text.replace('containerfile = "debian/Containerfile"', 'containerfile = "debian/Containerfile"\nregistry = "x"'),
            "aren't base settings",
        )

    def test_one_alias_per_base_and_repo(self):
        text = self.text + '\n[images.monk-debian2]\nrepo = "monk"\nbase = "debian"\npretty_name = "M"\ndescription = "d"\npublish = false\n'
        self.assertRejected(text, "monk:forky is already built by another entry")


if __name__ == "__main__":
    unittest.main()
