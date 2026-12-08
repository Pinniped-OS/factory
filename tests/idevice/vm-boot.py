#!/usr/bin/env python3
"""Boot an installed -idevice ostree disk in an arm64 QEMU VM (factory#298).

Run by .github/workflows/idevice-bootc-none.yml. It proves one thing: that
the -idevice initramfs's userspace (systemd, ostree-prepare-root and the
bootc parts) finds the root, mounts the ostree deployment named by the BLS
entry's ostree= argument, and switches root into it. The VM cannot test the
Apple storage, USB or console drivers, so the initramfs it boots is a
test-only variant with the virtio drivers added
(tests/idevice/99-pinniped-idevice-vm-test.conf). That variant is never used
for the blob or the size gate.

    vm-boot.py prepare --bls-entry E --boot-dir B --kernel-out F --info J
        Read the entry's kernel from the mounted /boot and write it as a raw
        arm64 Image. Fedora's vmlinuz is an EFI zboot image with a zstd
        payload. QEMU 8.2.2 (Ubuntu 24.04) unpacks zboot images for -kernel
        only with gzip (unpack_efi_zboot_image in hw/core/loader.c), so the
        blob tool's unpack_kernel does it here.

    vm-boot.py run --kernel F --initrd I --bls-entry E --disk D --out-prefix P
        Boot with direct kernel boot: the entry's options plus
        console=ttyAMA0 systemd.show_status=1. Write P-serial.log (the
        serial console), P-qemu.txt (the command line, accelerator and QEMU
        version), P-qemu.log (QEMU's own output) and P-result.json. Exit 0
        on a pass, 1 otherwise.

KVM with -cpu host when /dev/kvm is usable, else TCG with -cpu max (and
pauth-impdef=on, QEMU's fast pointer authentication; docs/system/arm/
cpu-features.rst). VM_ACCEL=kvm|tcg and VM_QEMU override both, for tests.
"""

import argparse
import importlib.machinery
import importlib.util
import json
import os
import re
import shlex
import signal
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
BLOB_TOOL = os.path.join(ROOT, "tools", "idevice", "pinniped-m1n1-blob")

# Seconds to wait for a verdict, by accelerator.
TIMEOUTS = {"kvm": 300, "tcg": 2700}
# After a pass, keep reading until a login prompt or multi-user, or this long.
SETTLE = 120
# After a failure marker, keep reading this long for context.
GRACE = 20

# Added to the entry's options. console=ttyAMA0 is QEMU virt's PL011 UART.
# systemd.show_status=1 makes sure the "[  OK  ]" status lines the markers
# read reach the console (systemd prints them unless "quiet" is set; this
# is test-only and changes nothing the initramfs does).
EXTRA_CMDLINE = "console=ttyAMA0 systemd.show_status=1"


def load_blob_tool():
    loader = importlib.machinery.SourceFileLoader("m1n1_blob", BLOB_TOOL)
    spec = importlib.util.spec_from_loader("m1n1_blob", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


# --- serial log markers -----------------------------------------------------
#
# Sources:
# - ostree's src/boot/ostree-prepare-root.service: Description "OSTree
#   Prepare OS/", a oneshot with RemainAfterExit, OnFailure=emergency.target.
#   systemd prints "[  OK  ] Finished <unit> - <description>." for it, or
#   "Finished <description>." with the older description-only format.
# - systemd's units/initrd-switch-root.{target,service}: Description "Switch
#   Root". src/core/main.c logs "Switching root." (log_notice) just before
#   the switch. Any of these marks that the initrd went to switch root.
# - After the switch, the real root's systemd prints its own status lines:
#   sysinit, basic and multi-user targets, and agetty's "login:" prompt on
#   the serial console. Only lines after the switch marker count.
# - Failure: an emergency target or shell (systemd's "emergency mode", the
#   locked-root message from sulogin, as Fedora bootc locks root), a dracut
#   initqueue timeout, a failed prepare-root or sysroot mount, a device
#   timeout, or a kernel panic.

ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]|\r")

PREPARE_OK = re.compile(
    r"\[\s*OK\s*\] (?:Finished|Started) .*(?:ostree-prepare-root\.service|OSTree Prepare OS/)"
)
SWITCH = re.compile(
    r"Switching root\."
    r"|Reached target .*(?:initrd-switch-root\.target|Switch Root)"
    r"|Starting .*(?:initrd-switch-root\.service|Switch Root)"
)
REAL_ROOT = re.compile(
    r"Reached target .*(?:sysinit\.target|basic\.target|multi-user\.target|graphical\.target"
    r"|System Initialization|Basic System|Multi-User System|Graphical Interface)"
    r"|\blogin:\s*$"
    r"|Welcome to (?!.*Initramfs)"
)
DONE = re.compile(r"\blogin:\s*$|Reached target .*(?:multi-user\.target|Multi-User System)")
FAILURE = re.compile(
    r"emergency mode|emergency\.target"
    r"|Cannot open access to console, the root account is locked"
    r"|dracut-initqueue.*timeout"
    r"|Could not boot\."
    r"|\[FAILED\].*(?:ostree-prepare-root|OSTree Prepare OS/|sysroot\.mount|/sysroot)"
    r"|\[ TIME \] Timed out waiting for device"
    r"|Kernel panic",
    re.IGNORECASE,
)


def clean_lines(text):
    return ANSI.sub("", text).splitlines()


def classify(text):
    """Read a serial log. Returns a dict with:

    verdict: "pass", "fail" or "pending" (no verdict yet: keep reading)
    done:    a pass that also reached a login prompt or multi-user
    reason:  one sentence
    markers: {name: [line number, line]} for the first match of each
    warnings: failure lines after the pass point (the real root's problem,
             not the initramfs's)
    """
    markers = {}
    warnings = []
    passed_at = None
    for n, line in enumerate(clean_lines(text), 1):
        if passed_at is None and FAILURE.search(line):
            markers.setdefault("failure", [n, line.strip()])
            break
        if passed_at is not None and FAILURE.search(line):
            warnings.append([n, line.strip()])
        if "prepare_root" not in markers and PREPARE_OK.search(line):
            markers["prepare_root"] = [n, line.strip()]
        if "switch_root" not in markers and SWITCH.search(line):
            markers["switch_root"] = [n, line.strip()]
        elif "switch_root" in markers and "real_root" not in markers and REAL_ROOT.search(line):
            markers["real_root"] = [n, line.strip()]
        if passed_at is None and {"prepare_root", "switch_root", "real_root"} <= markers.keys():
            passed_at = n
        if passed_at is not None and "done" not in markers and DONE.search(line):
            markers["done"] = [n, line.strip()]

    result = {"markers": markers, "warnings": warnings, "done": "done" in markers}
    if "failure" in markers:
        result["verdict"] = "fail"
        result["reason"] = f"failure marker before the switch to the real root: {markers['failure'][1]}"
    elif passed_at is not None:
        result["verdict"] = "pass"
        result["reason"] = (
            "ostree-prepare-root finished, the initrd switched root, and the real root's "
            "systemd came up"
        )
    else:
        result["verdict"] = "pending"
        missing = [m for m in ("prepare_root", "switch_root", "real_root") if m not in markers]
        result["reason"] = "not seen: " + ", ".join(missing)
    return result


# --- QEMU ---------------------------------------------------------------------


def choose_accel():
    forced = os.environ.get("VM_ACCEL")
    if forced in ("kvm", "tcg"):
        return forced, f"VM_ACCEL={forced}"
    if not os.path.exists("/dev/kvm"):
        return "tcg", "/dev/kvm does not exist"
    if not os.access("/dev/kvm", os.R_OK | os.W_OK):
        return "tcg", "/dev/kvm exists but is not readable and writable"
    return "kvm", "/dev/kvm is readable and writable"


def qemu_command(qemu, accel, kernel, initrd, cmdline, disk, serial_log, cpus=4, memory=4096):
    if accel == "kvm":
        cpu = ["-accel", "kvm", "-cpu", "host"]
    else:
        cpu = ["-accel", "tcg,thread=multi", "-cpu", "max,pauth-impdef=on"]
    return [
        qemu,
        "-M", "virt,gic-version=max",
        *cpu,
        "-smp", str(cpus),
        "-m", str(memory),
        "-kernel", kernel,
        "-initrd", initrd,
        "-append", cmdline,
        # virtio-mmio transport: needs only virtio_mmio and virtio_blk in the
        # initramfs, no PCI host driver. snapshot=on leaves the disk as
        # installed (writes go to a temporary file).
        "-drive", f"if=none,id=root,format=raw,snapshot=on,file={disk}",
        "-device", "virtio-blk-device,drive=root",
        "-nic", "none",
        "-display", "none",
        "-monitor", "none",
        "-serial", f"file:{serial_log}",
        "-no-reboot",
    ]


def qemu_version(qemu):
    try:
        r = subprocess.run([qemu, "--version"], capture_output=True, text=True, timeout=30)
        return (r.stdout.splitlines() or ["(no output)"])[0]
    except (OSError, subprocess.SubprocessError) as e:
        return f"unknown ({e})"


def stop(proc):
    if proc.poll() is not None:
        return
    proc.send_signal(signal.SIGTERM)
    try:
        proc.wait(timeout=15)
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait()


def read_text(path):
    try:
        with open(path, "rb") as f:
            return f.read().decode("utf-8", "replace")
    except FileNotFoundError:
        return ""


def run(opts):
    blob = load_blob_tool()
    entry = blob.parse_bls(opts.bls_entry)
    cmdline = f"{entry['options']} {EXTRA_CMDLINE}".strip()
    qemu = os.environ.get("VM_QEMU", "qemu-system-aarch64")
    accel, why = choose_accel()
    timeout = opts.timeout or TIMEOUTS[accel]
    serial_log = opts.out_prefix + "-serial.log"
    cmd = qemu_command(qemu, accel, opts.kernel, opts.initrd, cmdline, opts.disk, serial_log)
    version = qemu_version(qemu)

    with open(opts.out_prefix + "-qemu.txt", "w", encoding="utf-8") as f:
        f.write(f"accelerator: {accel} ({why})\n")
        f.write(f"timeout: {timeout}s\n")
        f.write(f"qemu: {version}\n")
        f.write(f"kernel command line: {cmdline}\n")
        f.write(shlex.join(cmd) + "\n")
    print(f"Accelerator: {accel} ({why}); timeout {timeout}s")
    print(f"QEMU: {version}")
    print(shlex.join(cmd), flush=True)

    open(serial_log, "w").close()
    start = time.monotonic()
    ended = ""
    with open(opts.out_prefix + "-qemu.log", "wb") as qlog:
        proc = subprocess.Popen(cmd, stdout=qlog, stderr=subprocess.STDOUT)
        try:
            passed = failed = None
            while True:
                time.sleep(opts.poll)
                now = time.monotonic()
                result = classify(read_text(serial_log))
                if result["verdict"] == "pass":
                    passed = passed or now
                    if result["done"]:
                        ended = "reached a login prompt or multi-user"
                        break
                    if now - passed >= SETTLE:
                        ended = f"passed; stopped {SETTLE}s later without a login prompt"
                        break
                elif result["verdict"] == "fail":
                    failed = failed or now
                    if now - failed >= opts.grace:
                        ended = "failure marker"
                        break
                if proc.poll() is not None:
                    ended = f"QEMU exited with status {proc.returncode}"
                    break
                if now - start >= timeout:
                    ended = f"timed out after {timeout}s"
                    break
        finally:
            stop(proc)
    elapsed = round(time.monotonic() - start)

    result = classify(read_text(serial_log))
    if result["verdict"] == "pending":
        result["verdict"] = "fail"
        result["reason"] = f"{ended}; {result['reason']}"
    result.update(
        accel=accel,
        accel_reason=why,
        timeout=timeout,
        elapsed=elapsed,
        ended=ended,
        qemu=version,
        cmdline=cmdline,
        command=shlex.join(cmd),
    )
    with open(opts.out_prefix + "-result.json", "w", encoding="utf-8") as f:
        json.dump(result, f, indent=2)
        f.write("\n")
    print(f"Verdict: {result['verdict']} after {elapsed}s ({ended}): {result['reason']}")
    for name, (n, line) in result["markers"].items():
        print(f"  {name}: line {n}: {line}")
    for n, line in result["warnings"]:
        print(f"::warning::after the switch to the real root, line {n}: {line}")
    return 0 if result["verdict"] == "pass" else 1


def prepare(opts):
    blob = load_blob_tool()
    entry = blob.parse_bls(opts.bls_entry)
    path = blob.resolve_boot_path(opts.boot_dir, entry["linux"])
    with open(path, "rb") as f:
        data = f.read()
    raw, fmt = blob.unpack_kernel(data)
    with open(opts.kernel_out, "wb") as f:
        f.write(raw)
    info = {
        "entry_linux": entry["linux"],
        "format": fmt,
        "size": len(data),
        "image_size": len(raw),
    }
    with open(opts.info, "w", encoding="utf-8") as f:
        json.dump(info, f, indent=2)
        f.write("\n")
    print(f"Kernel {entry['linux']}: {fmt}, {len(data)} bytes; raw Image {len(raw)} bytes")
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("prepare", help="write the entry's kernel as a raw Image")
    p.add_argument("--bls-entry", required=True)
    p.add_argument("--boot-dir", required=True)
    p.add_argument("--kernel-out", required=True)
    p.add_argument("--info", required=True)
    r = sub.add_parser("run", help="boot the disk and judge the serial log")
    r.add_argument("--kernel", required=True)
    r.add_argument("--initrd", required=True)
    r.add_argument("--bls-entry", required=True)
    r.add_argument("--disk", required=True)
    r.add_argument("--out-prefix", required=True)
    r.add_argument("--timeout", type=int, help="seconds (default 300 with KVM, 2700 with TCG)")
    r.add_argument("--poll", type=float, default=2.0, help=argparse.SUPPRESS)
    r.add_argument("--grace", type=float, default=GRACE, help=argparse.SUPPRESS)
    opts = ap.parse_args(argv)
    try:
        return prepare(opts) if opts.cmd == "prepare" else run(opts)
    except Exception as e:  # BlobError and OSError: one line, not a traceback
        if type(e).__name__ not in ("BlobError", "FileNotFoundError", "PermissionError"):
            raise
        print(f"vm-boot: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
