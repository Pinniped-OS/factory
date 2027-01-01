#!/usr/bin/env python3
"""Test build_files/check-gtk-desktop.py against a fake image layout.

Needs glib-compile-schemas, gsettings and gio (libglib2.0-bin).
"""
import os
from pathlib import Path
import subprocess
import tempfile


checker = Path(__file__).resolve().parents[1] / "build_files/check-gtk-desktop.py"
bazaar = "io.github.kolunmi.Bazaar.desktop"
other = "other.desktop"
entry = "[Desktop Entry]\nType=Application\nName={}\nExec=/bin/true %U\n"
handled = ("application/vnd.flatpak.ref", "x-scheme-handler/appstream")


with tempfile.TemporaryDirectory(prefix="gtk-desktop-test-") as tmp:
    root = Path(tmp)
    applications = root / "data/applications"
    applications.mkdir(parents=True)
    schemas = root / "schemas"
    schemas.mkdir()
    schema_file = schemas / "test.gschema.xml"

    def set_favorites(shell, phosh):
        schema_file.write_text(f"""<schemalist>
          <schema id="org.gnome.shell" path="/org/gnome/shell/">
            <key name="favorite-apps" type="as"><default>{shell}</default></key>
          </schema>
          <schema id="sm.puri.phosh" path="/sm/puri/phosh/">
            <key name="favorites" type="as"><default>{phosh}</default></key>
          </schema>
        </schemalist>""")
        subprocess.run(["glib-compile-schemas", "--strict", str(schemas)], check=True)

    def set_handlers(**overrides):
        lines = "".join(f"{m}={overrides.get(m, bazaar)};\n" for m in handled)
        (applications / "mimeapps.list").write_text(
            f"[Default Applications]\n{lines}")

    def setup():
        for name in (bazaar, other):
            (applications / name).write_text(entry.format(name))
        (applications / "org.gnome.Software.desktop").unlink(missing_ok=True)
        set_favorites(f"['{other}', '{bazaar}']", f"['{other}', '{bazaar}']")
        set_handlers()

    env = dict(os.environ, GSETTINGS_SCHEMA_DIR=str(schemas),
               XDG_DATA_DIRS=str(root / "data"), XDG_CONFIG_DIRS=str(root / "config"))

    def check(image):
        return subprocess.run(["python3", str(checker), image, str(applications)],
                              env=env, text=True, capture_output=True)

    def ok(image):
        result = check(image)
        assert result.returncode == 0, f"{image}: {result.stderr}"

    def fails(image, why):
        result = check(image)
        assert result.returncode != 0, f"{image}: expected a failure: {why}"
        assert result.stderr.strip(), f"{image}: failed without a message: {why}"

    for image in ("harbor", "hooded", "ribbon"):
        setup()
        ok(image)

        (applications / bazaar).unlink()
        fails(image, "Bazaar's desktop file is missing")
        setup()

        software = applications / "org.gnome.Software.desktop"
        software.write_text(entry.format("Software"))
        fails(image, "GNOME Software has a visible launcher")
        software.write_text(entry.format("Software") + "NoDisplay=true\n")
        ok(image)
        setup()

        (applications / other).unlink()
        fails(image, "a favorite is not installed")
        setup()

        set_handlers(**{"x-scheme-handler/appstream": other})
        fails(image, "Bazaar is not the appstream: handler")
        setup()
        (applications / "mimeapps.list").write_text("[Default Applications]\n")
        fails(image, "Bazaar is not the .flatpakref handler")
        setup()

        # A desktop-specific list beats mimeapps.list in the session.
        desktop_list = applications / ("gnome-mimeapps.list")
        desktop_list.write_text("[Default Applications]\n"
                                f"application/vnd.flatpak.ref={other};\n")
        fails(image, "gnome-mimeapps.list overrides the .flatpakref handler")
        desktop_list.unlink()

    setup()
    set_favorites(f"['{other}']", f"['{other}', '{bazaar}']")
    fails("harbor", "the GNOME dash lacks Bazaar")
    fails("ribbon", "the GNOME dash lacks Bazaar")
    ok("hooded")
    set_favorites(f"['{other}', '{bazaar}']", f"['{other}']")
    fails("hooded", "Phosh's favorites lack Bazaar")
    ok("harbor")
    ok("ribbon")
    set_favorites(f"['org.gnome.Software.desktop', '{bazaar}']", f"['{other}', '{bazaar}']")
    (applications / "org.gnome.Software.desktop").write_text(
        entry.format("Software") + "NoDisplay=true\n")
    fails("harbor", "GNOME Software is a favorite")
    fails("ribbon", "GNOME Software is a favorite")

    # The retro seals have no favorites: only the launcher and the handlers.
    for image in ("acrophoca", "enaliarctos"):
        setup()
        set_favorites("[]", "[]")
        ok(image)
        (applications / bazaar).unlink()
        fails(image, "Bazaar's desktop file is missing")
        setup()
        set_handlers(**{"x-scheme-handler/appstream": other})
        fails(image, "Bazaar is not the appstream: handler")

    print("GTK desktop checks passed")
