#!/usr/bin/env bash
# Bazaar is the software center on the GTK desktops (Harbor, Hooded, Ribbon and
# Acrophoca, Enaliarctos, so also their droidc and device overlays; factory#194). It's baked into the
# image: it has to work on first boot and under droidc, which has no systemd.
# Run by harbor/20-bazaar.sh, hooded/20-bazaar.sh, ribbon/30-bazaar.sh and
# {acrophoca,enaliarctos}/40-bazaar.sh.
#
# - Install: Fedora's package if there is one. Fedora 45 has none, so
#   bazaar.repo adds the ublue-os packages Copr, scoped to bazaar and
#   GPG-checked, for this install only.
# - Hide GNOME Software if some package still brings it in.
# - Make Bazaar the default for .flatpakref files and appstream: links.
#   Bazaar doesn't list .flatpakrepo files (application/vnd.flatpak.repo)
#   in its MimeType, so those stay unassigned.
# - Point the favorites at Bazaar, and drop favorites that aren't installed.
#   Acrophoca and Enaliarctos have no list of favorites.
set -euo pipefail

: "${CTX:?CTX must be set}"
apps=/usr/share/applications
bazaar=io.github.kolunmi.Bazaar.desktop

repo=/etc/yum.repos.d/pinniped-bazaar.repo
trap 'rm -f "${repo}"' EXIT
if [[ -z "$(dnf -q repoquery --available bazaar)" ]]; then
    echo "Fedora ${RELEASE:-?} has no bazaar package; using the ublue-os packages Copr"
    install -Dm0644 "${CTX}/build_files/bazaar.repo" "${repo}"
fi
dnf -y install bazaar
rm -f "${repo}"
[[ -f "${apps}/${bazaar}" ]] || { echo "bazaar did not install ${bazaar}" >&2; exit 1; }
rpm -q bazaar

# gnome-software can come back as a dependency of something else.
software="${apps}/org.gnome.Software.desktop"
if rpm -q gnome-software >/dev/null 2>&1; then
    echo "gnome-software is installed; packages that require it:" >&2
    rpm -q --whatrequires gnome-software >&2 || true
    dnf -q repoquery --installed --whatrequires gnome-software >&2 || true
    if [[ -f "${software}" ]]; then
        sed -i '/^NoDisplay=/d; /^\[Desktop Entry\]$/a NoDisplay=true' "${software}"
    fi
fi

python3 - "${apps}" "${bazaar}" <<'PY'
import ast
import configparser
import os
import subprocess
import sys
from pathlib import Path

apps, bazaar = Path(sys.argv[1]), sys.argv[2]

# Default handlers. /usr/share/applications/mimeapps.list is the image's
# default; /etc/xdg/mimeapps.list stays free for the admin. GNOME's own
# gnome-mimeapps.list names GNOME Software's launchers and wins over it in
# GNOME and Phosh sessions (XDG_CURRENT_DESKTOP) once those are installed,
# so set the same defaults there.
for name in ("mimeapps.list", "gnome-mimeapps.list"):
    path = apps / name
    if name != "mimeapps.list" and not path.is_file():
        continue
    config = configparser.ConfigParser(interpolation=None, strict=False)
    config.optionxform = str
    config.read(path)
    if not config.has_section("Default Applications"):
        config.add_section("Default Applications")
    for mime in ("application/vnd.flatpak.ref", "x-scheme-handler/appstream"):
        config["Default Applications"][mime] = f"{bazaar};"
    with path.open("w") as file:
        config.write(file, space_around_delimiters=False)

# Favorites: the schema's current default, with GNOME Software swapped for
# Bazaar (or Bazaar added, as Phosh's default has no store) and anything that
# isn't installed dropped. Fedora's dash default
# lists GNOME Software. The 80_ prefix lets the other overrides win, such as
# droidc's Phosh list.
if os.environ["IMAGE_NAME"] in ("acrophoca", "enaliarctos"):
    sys.exit()
if os.environ["IMAGE_NAME"] in ("harbor", "ribbon"):
    schema, key = "org.gnome.shell", "favorite-apps"
else:
    schema, key = "sm.puri.phosh", "favorites"
current = ast.literal_eval(subprocess.check_output(
    ["gsettings", "get", schema, key],
    env=dict(os.environ, GSETTINGS_BACKEND="memory"), text=True))
favorites = []
for name in current:
    name = bazaar if name == "org.gnome.Software.desktop" else name
    if (apps / name).is_file() and name not in favorites:
        favorites.append(name)
if bazaar not in favorites:
    favorites.append(bazaar)
print(f"{schema} {key}: {current} -> {favorites}")
Path("/usr/share/glib-2.0/schemas/80_pinniped-bazaar.gschema.override").write_text(
    f"[{schema}]\n{key}={favorites!r}\n")
PY
glib-compile-schemas --strict /usr/share/glib-2.0/schemas
