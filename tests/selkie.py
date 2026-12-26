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
      Checks Selkie's built-in image list (ImageCatalog.tuned), which it
      falls back to when it can't fetch or verify the catalog, against the
      catalog: every Pinniped OS image Selkie offers must be a signed droidc
      tag in the catalog, by its tag or an alias, with the same name and
      devices, so the picker shows the same thing either way.

  selkie.py accepts CATALOG.json [--published]
      Checks the catalog the way Selkie does before it uses it
      (PinnipedCatalog.verify): Selkie drops the whole catalog, and falls
      back to its built-in list, when any signed droidc entry breaks a rule.
      With --published the entries must also carry their digests, which only
      the catalog job adds.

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
    """ImageCatalog.tuned, parsed from the Kotlin source, and object PinnipedOs's constants."""
    obj = re.search(r"object PinnipedOs \{(.*?)\n\}", src, re.S)
    consts = dict(re.findall(r'const val (\w+) = "([^"]*)"', obj.group(1) if obj else src))
    block = src[src.index("val tuned") : src.index("val known")]
    out = []
    for m in re.finditer(r"TunedVariant\((.*?)\)(?=,\s*(?:TunedVariant|\)))", block, re.S):
        body = m.group(1)
        name = re.match(r'\s*"([^"]+)"', body).group(1)
        fits = sorted(x.lower() for x in re.findall(r"DeviceClass\.(\w+)", body))
        ref = None
        r = re.search(r'ref = PinnipedOs\.droidcRef\("([^"]+)"\)', body)
        if r:
            # PinnipedOs.droidcRef: the floating alias (fedora-droidc), or once the release.
            tag = consts.get("BASE") or consts.get("RELEASE")
            ref = f"{consts['REGISTRY']}/{r.group(1)}:{tag}-{consts['PLATFORM']}"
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
    if "BASE" in consts:
        if not any(e.get("base") == consts["BASE"] for e in catalog["images"] if e.get("platform") == "droidc"):
            problems.append(f"Selkie offers {consts['BASE']} images, the catalog has no droidc image on that base")
    elif consts.get("RELEASE") != catalog["release"]:
        problems.append(f"Selkie offers release {consts.get('RELEASE')}, the catalog is release {catalog['release']}")
    if consts.get("REGISTRY") != catalog["registry"]:
        problems.append(f"Selkie pulls from {consts.get('REGISTRY')}, the catalog lists {catalog['registry']}")
    # An entry by its own tag and by each alias.
    by_ref = {}
    for e in catalog["images"]:
        by_ref[e["ref"]] = e
        for alias in e.get("aliases") or []:
            by_ref.setdefault(f"{catalog['registry']}/{e['repo']}:{alias}", e)
    offered = set()
    by_name = {e["pretty_name"]: e for e in catalog["images"] if e.get("platform") == "droidc"}
    for v in variants:
        if v["ref"] is None:
            print(f"{v['name']}: Selkie shows it as coming later")
            e = by_name.get(v["name"])
            if e and not e["any_device"] and sorted(e["form_factors"]) != v["fits"]:
                print(f"::warning::{v['name']}: Selkie's built-in list has it for {v['fits']}, the catalog for "
                      f"{sorted(e['form_factors'])} ({e['description']})")
            continue
        offered.add(v["ref"])
        before = len(problems)
        e = by_ref.get(v["ref"])
        if e is None:
            problems.append(f"Selkie offers {v['name']} as {v['ref']}, which the catalog doesn't list")
            continue
        offered.add(e["ref"])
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


# app/.../ui/PinnipedCatalog.kt: what Selkie requires of the catalog.
MAX_CATALOG = 256 * 1024
REPOSITORY = re.compile(r"[a-z0-9]+(?:[._-][a-z0-9]+)*")
TAG = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}")
DIGEST = re.compile(r"sha256:[0-9a-f]{64}")
SESSIONS = {"none", "wayland", "screencast"}


def control(text):
    return any(ord(c) < 32 or 127 <= ord(c) < 160 for c in text)


def cmd_accepts(catalog_path, published):
    raw = open(catalog_path, "rb").read()
    problems = []
    if not 1 <= len(raw) <= MAX_CATALOG:
        problems.append(f"the catalog is {len(raw)} bytes; Selkie takes at most {MAX_CATALOG}")
    catalog = json.loads(raw.decode("utf-8"))
    if catalog.get("schema") != 1:
        problems.append(f"schema {catalog.get('schema')}, Selkie reads schema 1")
    if catalog.get("registry") != "ghcr.io/pinniped-os":
        problems.append(f"registry {catalog.get('registry')}, Selkie wants ghcr.io/pinniped-os")
    images = catalog.get("images") or []
    if len(images) > 256:
        problems.append(f"{len(images)} images; Selkie takes at most 256")
    tuned = [e for e in images if e.get("platform") == "droidc" and e.get("signed")]
    names = {}
    for e in tuned:
        r = e.get("ref")
        repo, tag = e.get("repo", ""), e.get("tag", "")
        if not (len(repo) <= 128 and REPOSITORY.fullmatch(repo) and TAG.fullmatch(tag)):
            problems.append(f"{r}: repo or tag isn't one Selkie accepts")
        if r != f"ghcr.io/pinniped-os/{repo}:{tag}":
            problems.append(f"{r}: the ref isn't ghcr.io/pinniped-os/{repo}:{tag}")
        if published and not (isinstance(e.get("digest"), str) and DIGEST.fullmatch(e["digest"])):
            problems.append(f"{r}: no sha256 digest ({e.get('digest')})")
        aliases = e.get("aliases")
        if not isinstance(aliases, list) or len(aliases) > 32 or not all(isinstance(a, str) and TAG.fullmatch(a) for a in aliases):
            problems.append(f"{r}: aliases Selkie won't take: {aliases}")
        name, desc = e.get("pretty_name") or "", e.get("description") or ""
        if not name.strip() or len(name) > 64 or control(name):
            problems.append(f"{r}: name Selkie won't take: {name!r}")
        if not desc.strip() or len(desc) > 512 or control(desc):
            problems.append(f"{r}: description Selkie won't take ({len(desc)} characters)")
        if e.get("session") not in SESSIONS:
            problems.append(f"{r}: session {e.get('session')!r}, Selkie knows {sorted(SESSIONS)}")
        for key in ("base", "form_factors", "any_device", "arches"):
            if key not in e:
                problems.append(f"{r}: no {key}, which Selkie reads")
        names.setdefault(name, set()).add(repo)
    # Each repo is one variant, named after its entries; two repos may not share a name.
    for name, repos in names.items():
        if len(repos) > 1:
            problems.append(f"{name} names {len(repos)} images ({', '.join(sorted(repos))}); Selkie drops the catalog")
    for p in problems:
        print(f"FAIL: {p}")
    if not problems:
        print(f"Selkie accepts the catalog: {len(tuned)} signed droidc images")
    return not problems


def cmd_apps(apps_path, preferred):
    data = json.load(open(apps_path))
    apps = {a["id"]: a for a in data.get("apps", [])}
    for want in preferred:
        a = apps.get(want)
        if a is None:
            continue
        # AppsTab.appOpen: Alone unless droidc says it can't start, it is a terminal
        # program, has no command or needs its desktop.
        alone = a.get("available", True) and not a.get("terminal") and a.get("argv") and not a.get("needs_desktop")
        print(
            json.dumps(
                {
                    "id": a["id"],
                    "name": a["name"],
                    "argv": a["argv"],
                    "alone": bool(alone),
                    "unavailable": a.get("unavailable_reason"),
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
    elif len(a) in (2, 3) and a[0] == "accepts" and a[2:] in ([], ["--published"]):
        ok = cmd_accepts(a[1], a[2:] == ["--published"])
    elif len(a) >= 2 and a[0] == "apps":
        ok = cmd_apps(a[1], a[2:])
    else:
        sys.exit(__doc__)
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
