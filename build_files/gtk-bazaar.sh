#!/usr/bin/env bash
# Software center and desktop defaults for the GTK desktop variants.
set -euo pipefail

available=$(dnf -q repoquery --available bazaar)
if [[ -z "${available}" ]]; then
    install -Dm0644 "${CTX}/build_files/bazaar.repo" \
        /usr/share/dnf5/repos.d/pinniped-bazaar.repo
fi
dnf -y install bazaar

software=/usr/share/applications/org.gnome.Software.desktop
if [[ -f "${software}" ]]; then
    echo "Packages requiring GNOME Software:"
    dnf -q repoquery --installed --whatrequires gnome-software || true
    sed -i '/^NoDisplay=/d; /^\[Desktop Entry\]$/a NoDisplay=true' "${software}"
fi

python3 - <<'PY'
import configparser
from pathlib import Path

path = Path("/usr/share/applications/mimeapps.list")
config = configparser.ConfigParser(interpolation=None)
config.optionxform = str
config.read(path)
if not config.has_section("Default Applications"):
    config.add_section("Default Applications")
for mime in ("application/vnd.flatpak.ref", "x-scheme-handler/appstream"):
    config["Default Applications"][mime] = "io.github.kolunmi.Bazaar.desktop;"
with path.open("w") as file:
    config.write(file, space_around_delimiters=False)
PY

if [[ "${IMAGE_NAME}" == harbor ]]; then
    schema=org.gnome.shell
    key=favorite-apps
    desktop_name=GNOME
    candidates=(firefox.desktop org.gnome.Nautilus.desktop org.gnome.Ptyxis.desktop io.github.kolunmi.Bazaar.desktop)
else
    schema=sm.puri.phosh
    key=favorites
    desktop_name=Phosh
    candidates=(org.gnome.Console.desktop org.gnome.Nautilus.desktop io.github.kolunmi.Bazaar.desktop org.gnome.Contacts.desktop)
fi
favorites=()
for desktop in "${candidates[@]}"; do
    [[ ! -f "/usr/share/applications/${desktop}" ]] || favorites+=("'${desktop}'")
done
joined=$(IFS=,; echo "${favorites[*]}")
printf '[%s]\n%s=[%s]\n[%s:%s]\n%s=[%s]\n' \
    "${schema}" "${key}" "${joined}" "${schema}" "${desktop_name}" "${key}" "${joined}" \
    > /usr/share/glib-2.0/schemas/99_pinniped-bazaar.gschema.override
glib-compile-schemas --strict /usr/share/glib-2.0/schemas
