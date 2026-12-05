#!/usr/bin/env python3
import os
from pathlib import Path
import subprocess
import tempfile


checker = Path(__file__).resolve().parents[1] / "build_files/check-gtk-desktop.py"
bazaar = "io.github.kolunmi.Bazaar.desktop"
with tempfile.TemporaryDirectory(prefix="gtk-desktop-test-") as tmp:
    root = Path(tmp)
    applications = root / "data/applications"
    applications.mkdir(parents=True)
    schemas = root / "schemas"
    schemas.mkdir()
    (schemas / "test.gschema.xml").write_text(f"""<schemalist>
      <schema id="org.gnome.shell" path="/org/gnome/shell/">
        <key name="favorite-apps" type="as"><default>['{bazaar}']</default></key>
      </schema>
      <schema id="sm.puri.phosh" path="/sm/puri/phosh/">
        <key name="favorites" type="as"><default>['{bazaar}']</default></key>
      </schema>
    </schemalist>""")
    subprocess.run(["glib-compile-schemas", "--strict", str(schemas)], check=True)
    desktop = applications / bazaar
    desktop.write_text("[Desktop Entry]\nType=Application\nName=Bazaar\n"
                       "Exec=/bin/true %U\nMimeType=application/vnd.flatpak.ref;"
                       "x-scheme-handler/appstream;\n")
    mimeapps = applications / "mimeapps.list"
    mimeapps.write_text("[Default Applications]\n"
                        f"application/vnd.flatpak.ref={bazaar};\n"
                        f"x-scheme-handler/appstream={bazaar};\n")
    (applications / "mimeinfo.cache").write_text(
        "[MIME Cache]\n"
        f"application/vnd.flatpak.ref={bazaar};\n"
        f"x-scheme-handler/appstream={bazaar};\n"
    )
    env = dict(os.environ, GSETTINGS_SCHEMA_DIR=str(schemas),
               GSETTINGS_BACKEND="memory", XDG_DATA_DIRS=str(root / "data"),
               XDG_CONFIG_DIRS=str(root / "config"))

    def check(image):
        return subprocess.run(["python3", str(checker), image, str(applications)],
                              env=env, text=True, capture_output=True)

    for image in ("harbor", "hooded"):
        result = check(image)
        assert result.returncode == 0, result.stderr
        desktop.unlink()
        assert check(image).returncode != 0
        desktop.write_text("[Desktop Entry]\nType=Application\nName=Bazaar\n"
                           "Exec=/bin/true %U\nMimeType=application/vnd.flatpak.ref;"
                           "x-scheme-handler/appstream;\n")
        software = applications / "org.gnome.Software.desktop"
        software.write_text("[Desktop Entry]\nName=Software\n")
        assert check(image).returncode != 0
        software.write_text("[Desktop Entry]\nName=Software\nNoDisplay=true\n")
        assert check(image).returncode == 0
        software.unlink()
        original = mimeapps.read_text()
        (applications / "other.desktop").write_text(
            "[Desktop Entry]\nType=Application\nName=Other\nExec=/bin/true %U\n"
        )
        mimeapps.write_text(original.replace(
            f"x-scheme-handler/appstream={bazaar};", "x-scheme-handler/appstream=other.desktop;"
        ))
        assert check(image).returncode != 0
        mimeapps.write_text(original)
    schema_file = schemas / "test.gschema.xml"
    schema_file.write_text(schema_file.read_text().replace(
        f"['{bazaar}']", f"['{bazaar}', 'missing.desktop']"
    ))
    subprocess.run(["glib-compile-schemas", "--strict", str(schemas)], check=True)
    assert check("harbor").returncode != 0
    assert check("hooded").returncode != 0
    print("GTK desktop checks passed")
