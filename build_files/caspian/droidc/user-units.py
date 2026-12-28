#!/usr/bin/python3
"""Make user units for Caspian's webOS services from their system units.

droidc runs the guest without systemd as PID 1: the only manager is the
user's (`systemd --user`, or droidc's own stand-in for it), so the image's
system units never start there. This writes each webOS service's unit again
as a user unit, changing only what a user manager can't do, and a target
that starts them all. The packaged system units stay the source: a unit
that gains a setting this script doesn't know fails the build.

Usage: user-units.py SYSTEM_DIR USER_DIR
"""

import pathlib
import sys

TARGET = "caspian-session.target"

# The services of the session, by their packaged unit names.
UNITS = [
    "ls-hubd.service",
    "configd.service",
    "db8-pre-config.service",
    "db8-maindb.service",
    "db8-mediadb.service",
    "db8-tempdb.service",
    "db8.service",
    "configurator-db8.service",
    "luna-sysservice.service",
    "settings-service.service",
    "luna-authmanager.service",
    "nyx.target",
    "luna-displaymanager.service",
    "sam.service",
    "luna-appmanager.service",
]

# Written by hand in install.sh: it draws in Selkie's compositor.
COMPOSITOR = "surface-manager-daemon.service"

# surface-manager.service only starts the compositor's own unit.
RENAMED = {"surface-manager.service": COMPOSITOR}

DEPENDENCIES = {
    "Requires", "Requisite", "Wants", "BindsTo", "PartOf", "Upholds",
    "After", "Before", "Conflicts",
}

# Kept as they are.
KEPT = {
    "Unit": {"Description", "StartLimitBurst", "StartLimitIntervalSec"},
    "Service": {
        "Type", "ExecStart", "ExecStartPre", "ExecStartPost", "ExecStop",
        "ExecStopPost", "Environment", "EnvironmentFile", "Restart",
        "RestartSec", "RemainAfterExit", "TimeoutStartSec", "TimeoutStopSec",
        "BusName", "StandardOutput", "StandardError",
    },
}

# Runs a command with the session's settings.
ENV = "/usr/libexec/pinniped-os/caspian-env"

# Left out. A user manager has its own default dependencies and its own
# shutdown.target, and the guest's one user may not raise a priority.
DROPPED = {
    "Unit": {"DefaultDependencies"},
    "Service": {"Nice", "OOMScoreAdjust"},
}

# A system manager makes these under /var/lib and /run. A user manager
# would make them in the user's home, where the services don't look.
DIRECTORIES = {
    "StateDirectory": "/var/lib",
    "RuntimeDirectory": "/run",
}
DIRECTORY_OPTIONS = {
    "StateDirectoryMode", "RuntimeDirectoryMode", "RuntimeDirectoryPreserve",
}


def convert(name: str, text: str) -> str:
    known = set(UNITS) | {COMPOSITOR}
    out: list[str] = [f"# From /usr/lib/systemd/system/{name}, for droidc: see\n"
                      "# build_files/caspian/droidc/user-units.py in Pinniped-OS/factory.\n"]
    section = None
    made: list[tuple[str, str]] = []
    modes: dict[str, str] = {}
    body: list[tuple[str | None, str]] = []
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith(("#", ";")):
            continue
        if line.startswith("["):
            section = line.strip("[]")
            if section != "Install":
                body.append((section, line))
            continue
        if section == "Install":
            continue
        key, sep, value = line.partition("=")
        key, value = key.strip(), value.strip()
        if not sep or section not in KEPT:
            sys.exit(f"{name}: can't read '{line}' in [{section}]")
        if section == "Unit" and key in DEPENDENCIES:
            names = [RENAMED.get(n, n) for n in value.split()]
            names = [n for n in names if n in known]
            if names:
                body.append((section, f"{key}={' '.join(names)}"))
        elif section == "Service" and key == "ExecStart":
            # The size of the interface, from caspian-droidc-session, for
            # the applications the service starts.
            if not value.startswith("/"):
                sys.exit(f"{name}: ExecStart={value}: a prefix is new to "
                         "user-units.py")
            body.append((section, f"{key}={ENV} {value}"))
        elif key in KEPT[section]:
            body.append((section, f"{key}={value}"))
        elif key in DROPPED[section]:
            continue
        elif section == "Service" and key in DIRECTORIES:
            made += [(key, f"{DIRECTORIES[key]}/{d}") for d in value.split()]
        elif section == "Service" and key in DIRECTORY_OPTIONS:
            if key.endswith("Mode"):
                modes[key.removesuffix("Mode")] = value
        else:
            sys.exit(f"{name}: [{section}] {key}= is new to user-units.py; "
                     "decide what a user unit does with it")
    for section, line in body:
        if line.startswith("["):
            out.append(f"\n{line}\n")
            if section == "Unit" and name.endswith(".service"):
                # Stopping the session's target stops its services. Not on
                # a target: systemd orders a target after what it is part
                # of, and the session's target after what it wants.
                out.append(f"PartOf={TARGET}\n")
            if section == "Service":
                for kind, path in made:
                    mode = modes.get(kind, "0755")
                    out.append(f"ExecStartPre=/usr/bin/mkdir -p -m {mode} {path}\n")
        else:
            out.append(f"{line}\n")
    return "".join(out)


def main() -> int:
    system, user = (pathlib.Path(p) for p in sys.argv[1:3])
    user.mkdir(parents=True, exist_ok=True)
    for name in UNITS:
        source = system / name
        if not source.is_file():
            sys.exit(f"{source} is missing: the webOS packages changed their units")
        (user / name).write_text(convert(name, source.read_text()))
    wants = " ".join(UNITS + [COMPOSITOR])
    (user / TARGET).write_text(
        "[Unit]\n"
        "Description=Caspian's webOS services and card shell, under droidc\n"
        f"Wants={wants}\n"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
