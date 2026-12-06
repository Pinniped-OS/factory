#!/usr/bin/env python3
"""What Selkie would do with an image, for the droidc gate and the catalog check.

The rules here are ported from Selkie at the commit in tests/selkie.ref. Port
again when that ref moves (the files are named next to each function).

  selkie.py sessions SESSIONS.json CATALOG.json ID
      SESSIONS.json is `droidc session list` (its .data). For every device the
      catalog entry ID suits, picks the session Selkie starts there, as
      SessionChoice.choose does with no choice of the user's, and checks it
      is the catalog's session (none, screencast or wayland) and either the
      image's default or one made for that device. Prints one line
      per device and the id Selkie picks on the image's first device.

  selkie.py picker CATALOG.json ImageCatalog.kt
      Checks Selkie's built-in image list (ImageCatalog.tuned) against the
      catalog: every Pinniped OS image Selkie offers must be a signed droidc
      tag in the catalog with the same name and devices, so the picker
      shows the same thing whether it reads the catalog or its own list.

  selkie.py apps APPS.json PREFERRED...
      APPS.json is `droidc apps` (its .data). Prints the apps from PREFERRED
      (desktop ids) that Selkie would open on their own (AppsTab.appOpen),
      one JSON object per line.

Exit status 1 when a check fails; every problem is printed first.
"""

import json
import re
import sys

# app/.../ui/ImageCatalog.kt: DeviceClass. app/.../engine/SessionChoice.kt:
# formFactor(): droidc's name for each, a fold being a tablet while open.
FORM_FACTOR = {
    "phone": "phone",
    "foldable": "tablet",
    "tablet": "tablet",
    "desktop": "desktop",
    "tv": "tv",
    "watch": "watch",
    "xr": "xr",
    "car": "car",
}
DEVICES = list(FORM_FACTOR)


def choose(sessions, default_id, form_factor):
    """SessionChoice.choose with byDevice = true and nothing chosen."""
    runnable = [s for s in sessions if s.get("runnable")]
    default = next((s for s in runnable if s["id"] == default_id), runnable[0] if runnable else None)

    def ffs(s):
        return s.get("form_factors") or []

    def fits(s):
        return not ffs(s) or form_factor in ffs(s)

    for s in runnable:
        if form_factor in ffs(s):
            return s
    if default is not None and fits(default):
        return default
    for s in runnable:
        if not ffs(s):
            return s
    return default


def entry(catalog, image_id):
    for e in catalog["images"]:
        if e["id"] == image_id:
            return e
    sys.exit(f"no image {image_id} in the catalog")


def cmd_sessions(sessions_path, catalog_path, image_id):
    data = json.load(open(sessions_path))
    sessions = data.get("sessions", [])
    e = entry(json.load(open(catalog_path)), image_id)
    want = e.get("session", "none")
    devices = e["form_factors"] or DEVICES
    problems = []
    for s in sessions:
        print(
            f"session {s['id']}: runnable={s.get('runnable')} renderer={s.get('renderer')} "
            f"form_factors={s.get('form_factors')} problem={s.get('problem')}"
        )
    first = None
    for d in devices:
        s = choose(sessions, data.get("default"), FORM_FACTOR[d])
        got = (s or {}).get("renderer") or "none"
        name = s["id"] if s else "-"
        print(f"{d} ({FORM_FACTOR[d]}): Selkie starts {name} ({got})")
        if got != want:
            problems.append(f"on a {d} Selkie would start {name} ({got}), but {image_id} must start a {want} session")
        elif s and s["id"] != data.get("default") and FORM_FACTOR[d] not in (s.get("form_factors") or []):
            # Selkie fell back to a session made for no device in particular, not the image's own.
            problems.append(
                f"on a {d} Selkie would start {name}, a fallback, not {data.get('default')}: "
                f"the catalog recommends {image_id} there but no session names {FORM_FACTOR[d]}"
            )
        if first is None:
            first = name
    if want == "none" and any(s.get("runnable") for s in sessions):
        problems.append(f"{image_id} has no session, but droidc offers {[s['id'] for s in sessions if s.get('runnable')]}")
    for p in problems:
        print(f"FAIL: {p}")
    print(f"first-device-session={first}")
    return not problems


def kotlin_variants(src):
    """ImageCatalog.tuned, parsed from the Kotlin source."""
    consts = dict(re.findall(r'const val (\w+) = "([^"]*)"', src))
    block = src[src.index("val tuned") : src.index("val known")]
    out = []
    for m in re.finditer(r"TunedVariant\((.*?)\)(?=,\s*(?:TunedVariant|\)))", block, re.S):
        body = m.group(1)
        name = re.match(r'\s*"([^"]+)"', body).group(1)
        fits = sorted(x.lower() for x in re.findall(r"DeviceClass\.(\w+)", body))
        ref = None
        r = re.search(r'ref = PinnipedOs\.droidcRef\("([^"]+)"\)', body)
        if r:
            ref = f"{consts['REGISTRY']}/{r.group(1)}:{consts['RELEASE']}-{consts['PLATFORM']}"
        elif re.search(r'ref = "([^"]+)"', body):
            ref = re.search(r'ref = "([^"]+)"', body).group(1)
        out.append(
            {
                "name": name,
                "fits": fits,
                "ref": ref,
                "any_device": "anyDevice = true" in body,
                "signed": "signed = true" in body,
            }
        )
    if not out:
        sys.exit("found no TunedVariant in ImageCatalog.kt; has Selkie changed how it lists images?")
    return consts, out


def cmd_picker(catalog_path, kt_path):
    catalog = json.load(open(catalog_path))
    consts, variants = kotlin_variants(open(kt_path).read())
    problems = []
    if consts.get("RELEASE") != catalog["release"]:
        problems.append(f"Selkie offers release {consts.get('RELEASE')}, the catalog is release {catalog['release']}")
    if consts.get("REGISTRY") != catalog["registry"]:
        problems.append(f"Selkie pulls from {consts.get('REGISTRY')}, the catalog lists {catalog['registry']}")
    by_ref = {e["ref"]: e for e in catalog["images"]}
    offered = set()
    for v in variants:
        if v["ref"] is None:
            print(f"{v['name']}: Selkie shows it as coming later")
            continue
        offered.add(v["ref"])
        before = len(problems)
        e = by_ref.get(v["ref"])
        if e is None:
            problems.append(f"Selkie offers {v['name']} as {v['ref']}, which the catalog doesn't list")
            continue
        if e.get("platform") != "droidc":
            problems.append(f"{v['ref']} is in Selkie's picker but isn't a droidc tag")
        if e["pretty_name"] != v["name"]:
            problems.append(f"{v['ref']}: Selkie calls it {v['name']}, the catalog {e['pretty_name']}")
        if v["signed"] != e["signed"]:
            problems.append(f"{v['ref']}: signed is {v['signed']} in Selkie, {e['signed']} in the catalog")
        if v["any_device"] != e["any_device"]:
            problems.append(f"{v['ref']}: any device is {v['any_device']} in Selkie, {e['any_device']} in the catalog")
        if sorted(e["form_factors"]) != v["fits"]:
            problems.append(f"{v['ref']}: Selkie recommends it for {v['fits']}, the catalog for {sorted(e['form_factors'])}")
        if len(problems) == before:
            print(f"{v['name']}: {v['ref']} matches ({', '.join(v['fits']) or 'any device'})")
    for e in catalog["images"]:
        if e.get("platform") == "droidc" and e["ref"] not in offered:
            print(f"::warning::{e['ref']} is in the catalog but Selkie's built-in list doesn't offer it yet")
    for p in problems:
        print(f"FAIL: {p}")
    return not problems


def cmd_apps(apps_path, preferred):
    data = json.load(open(apps_path))
    apps = {a["id"]: a for a in data.get("apps", [])}
    for want in preferred:
        a = apps.get(want)
        if a is None:
            continue
        # AppsTab.appOpen: Alone unless it is a terminal program, has no command or needs its desktop.
        alone = not a.get("terminal") and a.get("argv") and not a.get("needs_desktop")
        print(
            json.dumps(
                {
                    "id": a["id"],
                    "name": a["name"],
                    "argv": a["argv"],
                    "alone": bool(alone),
                    "wm_class": a.get("startup_wm_class"),
                    "dbus": a.get("dbus_activatable"),
                    "icon": (a.get("icon") or {}).get("host_path"),
                    "path": a["path"],
                }
            )
        )
    return True


def main():
    a = sys.argv[1:]
    if len(a) == 4 and a[0] == "sessions":
        ok = cmd_sessions(a[1], a[2], a[3])
    elif len(a) == 3 and a[0] == "picker":
        ok = cmd_picker(a[1], a[2])
    elif len(a) >= 2 and a[0] == "apps":
        ok = cmd_apps(a[1], a[2:])
    else:
        sys.exit(__doc__)
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
