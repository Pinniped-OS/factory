#!/usr/bin/env bash
# Exercise wallpaper defaults with real GSettings schemas, without an image build.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
python3 - "${repo}/build_files/check-wallpapers.py" \
    "${repo}/system_files/hooded/usr/share/glib-2.0/schemas/90_pinniped-hooded.gschema.override" <<'PY'
import os
from pathlib import Path
import subprocess
import sys
import tempfile


with tempfile.TemporaryDirectory(prefix="wallpaper-check-") as tmp:
    root = Path(tmp)
    assets = {
        name: root / name
        for name in ("adwaita-l.jxl", "adwaita-d.jxl", "adwaita-timed.xml", "blobs-d.svg")
    }
    for asset in assets.values():
        asset.touch()
    (root / "wallpapers.gschema.xml").write_text(f"""<schemalist>
      <schema id="org.gnome.desktop.background" path="/org/gnome/desktop/background/">
        <key name="picture-uri" type="s">
          <default>'{assets["adwaita-l.jxl"].as_uri()}'</default>
        </key>
        <key name="picture-uri-dark" type="s">
          <default>'{assets["adwaita-d.jxl"].as_uri()}'</default>
        </key>
      </schema>
      <schema id="org.gnome.desktop.screensaver" path="/org/gnome/desktop/screensaver/">
        <key name="picture-uri" type="s">
          <default>'{assets["adwaita-timed.xml"].as_uri()}'</default>
        </key>
      </schema>
    </schemalist>""")
    (root / "00_mobi.Phosh.gschema.override").write_text(
        "[org.gnome.desktop.screensaver:Phosh]\n"
        f"picture-uri='{assets['blobs-d.svg'].as_uri()}'\n"
    )
    subprocess.run(["glib-compile-schemas", "--strict", tmp], check=True)
    env = dict(os.environ, GSETTINGS_SCHEMA_DIR=tmp)

    def run_check():
        return subprocess.run(
            ["python3", sys.argv[1]], env=env, text=True, capture_output=True
        )

    result = run_check()
    assert result.returncode == 0, result.stderr
    for name, asset in assets.items():
        asset.unlink()
        result = run_check()
        assert result.returncode != 0, f"Missing {name} was accepted"
        assert name in result.stderr, result.stderr
        if name == "blobs-d.svg":
            assert "(Phosh)" in result.stderr, result.stderr
        asset.touch()
    print("Wallpaper checks passed: generic, dark, timed, and Phosh defaults")

    # Fedora 45 ships static Adwaita images, but no timed wallpaper.
    assets["adwaita-timed.xml"].unlink()
    (root / Path(sys.argv[2]).name).write_text(
        Path(sys.argv[2]).read_text().replace("/usr/share/backgrounds/gnome", tmp)
    )
    subprocess.run(["glib-compile-schemas", "--strict", tmp], check=True)
    result = run_check()
    assert result.returncode == 0, result.stderr
    for desktop, name in (("", "adwaita-d.jxl"), ("Phosh", "blobs-d.svg")):
        value = subprocess.check_output(
            ["gsettings", "get", "org.gnome.desktop.screensaver", "picture-uri"],
            env=dict(env, GSETTINGS_BACKEND="memory", XDG_CURRENT_DESKTOP=desktop),
            text=True,
        ).strip()
        assert value == f"'{assets[name].as_uri()}'", value
    assets["adwaita-d.jxl"].unlink()
    result = run_check()
    assert result.returncode != 0 and "adwaita-d.jxl" in result.stderr, result.stderr
    print("Hooded override passed: static Adwaita, Phosh preserved, missing file rejected")
PY
