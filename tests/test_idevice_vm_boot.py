"""The -idevice VM boot check (tests/idevice/vm-boot.py), factory#298.

The real boot needs an arm64 runner and minutes per run; the workflow
.github/workflows/idevice-bootc-none.yml does that. This checks what a fake
can: the serial log verdicts, the QEMU command line, and the control flow
with a fake qemu-system-aarch64 that writes a canned serial log.

The serial fixtures are written from the strings in the sources the script
cites (ostree's ostree-prepare-root.service, systemd's status line format and
initrd-switch-root units, sulogin's locked-root message), not copied from a
real boot.
"""

import gzip
import importlib.machinery
import importlib.util
import json
import os
import stat
import subprocess
import sys
import tempfile
import textwrap
import unittest

from test_m1n1_blob import fake_image, fake_zboot

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = os.path.join(ROOT, "tests", "idevice", "vm-boot.py")

_loader = importlib.machinery.SourceFileLoader("vm_boot", SCRIPT)
_spec = importlib.util.spec_from_loader("vm_boot", _loader)
vm = importlib.util.module_from_spec(_spec)
_loader.exec_module(vm)

GREEN, NORMAL = "\x1b[0;32m", "\x1b[0m"


def ok(text):
    return f"[{GREEN}  OK  {NORMAL}] {text}\r\n"


INITRD = (
    "[    1.234567] Run /init as init process\r\n"
    + "\x1b[0;1;39mBooting initrd of \x1b[0mFedora Linux 45\x1b[0;1;39m.\x1b[0m\r\n"
    + ok("Reached target sysinit.target - System Initialization.")
    + ok("Found device dev-disk-by\\x2duuid-1234.device - /dev/disk/by-uuid/1234.")
    + ok("Mounted sysroot.mount - /sysroot.")
    + ok("Finished ostree-prepare-root.service - OSTree Prepare OS/.")
    + ok("Reached target initrd-root-fs.target - Initrd Root File System.")
    + ok("Reached target initrd-switch-root.target - Switch Root.")
    + "         Starting initrd-switch-root.service - Switch Root...\r\n"
    + "[    9.876543] systemd-journald[200]: Received SIGTERM from PID 1 (systemd).\r\n"
)
REAL_ROOT = (
    "\r\n\x1b[0;1;39mWelcome to \x1b[0mFedora Linux 45 (Forty Five)\x1b[0;1;39m!\x1b[0m\r\n\r\n"
    + ok("Reached target sysinit.target - System Initialization.")
    + ok("Reached target basic.target - Basic System.")
    + ok("Reached target multi-user.target - Multi-User System.")
    + "\r\nFedora Linux 45 (Forty Five)\r\nKernel 7.3.8 on aarch64 (ttyAMA0)\r\n\r\nlocalhost login: "
)
LOCKED = (
    "[ TIME ] Timed out waiting for device dev-disk-by\\x2duuid-1234.device.\r\n"
    + ok("Reached target emergency.target - Emergency Mode.")
    + "Cannot open access to console, the root account is locked.\r\n"
    + "See sulogin(8) man page for more details.\r\n"
    + "\r\nPress Enter to continue.\r\n"
)
PREPARE_FAILED = (
    ok("Mounted sysroot.mount - /sysroot.")
    + "[\x1b[0;1;31mFAILED\x1b[0m] Failed to start ostree-prepare-root.service - OSTree Prepare OS/.\r\n"
    + "See 'systemctl status ostree-prepare-root.service' for details.\r\n"
)


class Classify(unittest.TestCase):
    def test_full_boot_passes(self):
        r = vm.classify(INITRD + REAL_ROOT)
        self.assertEqual(r["verdict"], "pass")
        self.assertTrue(r["done"])
        self.assertIn("OSTree Prepare OS/", r["markers"]["prepare_root"][1])
        self.assertIn("Switch Root", r["markers"]["switch_root"][1])
        # The first real-root line after the switch: the welcome banner.
        self.assertIn("Welcome to Fedora Linux 45", r["markers"]["real_root"][1])
        self.assertIn("multi-user.target", r["markers"]["done"][1])
        self.assertEqual(r["warnings"], [])

    def test_switch_without_real_root_is_pending(self):
        # sysinit.target in the initrd comes before the switch: not counted.
        r = vm.classify(INITRD)
        self.assertEqual(r["verdict"], "pending")
        self.assertIn("real_root", r["reason"])
        self.assertNotIn("real_root", r["markers"])

    def test_pass_before_login_is_not_done(self):
        r = vm.classify(INITRD + "\r\nWelcome to Fedora Linux 45 (Forty Five)!\r\n")
        self.assertEqual(r["verdict"], "pass")
        self.assertFalse(r["done"])

    def test_locked_root_emergency_fails(self):
        r = vm.classify("[    1.0] Run /init as init process\r\n" + LOCKED)
        self.assertEqual(r["verdict"], "fail")
        self.assertIn("Timed out waiting for device", r["markers"]["failure"][1])

    def test_emergency_shell_alone_fails(self):
        r = vm.classify("Cannot open access to console, the root account is locked.\n")
        self.assertEqual(r["verdict"], "fail")

    def test_prepare_root_failure_fails(self):
        r = vm.classify(PREPARE_FAILED)
        self.assertEqual(r["verdict"], "fail")
        self.assertIn("FAILED", r["markers"]["failure"][1])

    def test_dracut_timeout_and_panic_fail(self):
        for line in (
            "[  200.1] dracut-initqueue[300]: Warning: dracut-initqueue: timeout, still waiting\n",
            "[    2.0] Kernel panic - not syncing: VFS: Unable to mount root fs\n",
        ):
            self.assertEqual(vm.classify(line)["verdict"], "fail", line)

    def test_failure_after_the_switch_is_a_warning(self):
        text = INITRD + "Welcome to Fedora Linux 45!\n" + LOCKED
        r = vm.classify(text)
        self.assertEqual(r["verdict"], "pass")
        self.assertTrue(r["warnings"])

    def test_nothing_is_pending(self):
        r = vm.classify("")
        self.assertEqual(r["verdict"], "pending")
        self.assertEqual(r["markers"], {})


class Command(unittest.TestCase):
    def test_kvm_and_tcg(self):
        args = ("qemu", "K", "I", "root=UUID=x rw", "D.raw", "S.log")
        kvm = vm.qemu_command(args[0], "kvm", *args[1:])
        tcg = vm.qemu_command(args[0], "tcg", *args[1:])
        self.assertIn("host", kvm)
        self.assertIn("kvm", kvm)
        self.assertIn("max,pauth-impdef=on", tcg)
        for cmd in (kvm, tcg):
            self.assertEqual(cmd[cmd.index("-kernel") + 1], "K")
            self.assertEqual(cmd[cmd.index("-initrd") + 1], "I")
            self.assertEqual(cmd[cmd.index("-append") + 1], "root=UUID=x rw")
            self.assertEqual(cmd[cmd.index("-serial") + 1], "file:S.log")
            self.assertIn("if=none,id=root,format=raw,snapshot=on,file=D.raw", cmd)
            self.assertIn("virt,gic-version=max", cmd)


FAKE_QEMU = textwrap.dedent(
    """\
    #!{python}
    import os, sys, time
    if "--version" in sys.argv:
        print("QEMU emulator version 8.2.2 (fake)")
        sys.exit(0)
    with open(os.environ["CALLS"], "a") as f:
        f.write(" ".join(sys.argv[1:]) + "\\n")
    serial = sys.argv[sys.argv.index("-serial") + 1].split(":", 1)[1]
    with open(serial, "w") as f:
        f.write(os.environ.get("SERIAL", ""))
    if os.environ.get("FAKE_EXIT"):
        sys.exit(1)
    while True:
        time.sleep(0.1)
    """
)


class Run(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        d = self.tmp.name
        self.qemu = os.path.join(d, "qemu-system-aarch64")
        with open(self.qemu, "w") as f:
            f.write(FAKE_QEMU.format(python=sys.executable))
        os.chmod(self.qemu, os.stat(self.qemu).st_mode | stat.S_IXUSR)
        self.entry = os.path.join(d, "ostree-1.conf")
        with open(self.entry, "w") as f:
            f.write(
                "title Fedora Linux 45\nversion 1\n"
                "linux /boot/ostree/default-abc/vmlinuz-7.3.8\n"
                "initrd /boot/ostree/default-abc/initramfs-7.3.8.img\n"
                "options root=UUID=1234 rw ostree=/ostree/boot.1/default/abc/0\n"
            )
        self.calls = os.path.join(d, "calls")

    def run_vm(self, serial, *extra, fake_exit=False):
        env = dict(os.environ, VM_QEMU=self.qemu, VM_ACCEL="tcg", CALLS=self.calls, SERIAL=serial)
        if fake_exit:
            env["FAKE_EXIT"] = "1"
        prefix = os.path.join(self.tmp.name, "vm")
        r = subprocess.run(
            [sys.executable, SCRIPT, "run", "--kernel", "K", "--initrd", "I",
             "--bls-entry", self.entry, "--disk", "D.raw", "--out-prefix", prefix,
             "--poll", "0.2", "--grace", "0.5", *extra],
            env=env, capture_output=True, text=True, timeout=60,
        )
        with open(prefix + "-result.json") as f:
            result = json.load(f)
        with open(prefix + "-qemu.txt") as f:
            qemu_txt = f.read()
        return r, result, qemu_txt

    def test_pass_stops_at_login(self):
        r, result, qemu_txt = self.run_vm(INITRD + REAL_ROOT)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(result["verdict"], "pass")
        self.assertEqual(result["accel"], "tcg")
        self.assertEqual(
            result["cmdline"],
            "root=UUID=1234 rw ostree=/ostree/boot.1/default/abc/0 console=ttyAMA0 systemd.show_status=1",
        )
        self.assertIn("8.2.2 (fake)", qemu_txt)
        self.assertIn("accelerator: tcg (VM_ACCEL=tcg)", qemu_txt)
        with open(self.calls) as f:
            self.assertIn("-append", f.read())

    def test_emergency_fails(self):
        r, result, _ = self.run_vm(LOCKED, "--timeout", "30")
        self.assertEqual(r.returncode, 1)
        self.assertEqual(result["verdict"], "fail")
        self.assertEqual(result["ended"], "failure marker")

    def test_timeout_fails(self):
        r, result, _ = self.run_vm(INITRD, "--timeout", "1")
        self.assertEqual(r.returncode, 1)
        self.assertEqual(result["verdict"], "fail")
        self.assertIn("timed out after 1s", result["reason"])
        self.assertIn("real_root", result["reason"])

    def test_qemu_exit_fails(self):
        r, result, _ = self.run_vm("", fake_exit=True)
        self.assertEqual(r.returncode, 1)
        self.assertIn("QEMU exited with status 1", result["reason"])


class Prepare(unittest.TestCase):
    def test_zboot_kernel_is_unpacked(self):
        image = fake_image("4k")
        with tempfile.TemporaryDirectory() as d:
            kdir = os.path.join(d, "boot", "ostree", "default-abc")
            os.makedirs(kdir)
            with open(os.path.join(kdir, "vmlinuz-7.3.8"), "wb") as f:
                f.write(fake_zboot(image))
            entry = os.path.join(d, "entry.conf")
            with open(entry, "w") as f:
                f.write("linux /boot/ostree/default-abc/vmlinuz-7.3.8\noptions root=UUID=1 rw\n")
            out, info = os.path.join(d, "Image"), os.path.join(d, "kernel.json")
            r = subprocess.run(
                [sys.executable, SCRIPT, "prepare", "--bls-entry", entry,
                 "--boot-dir", os.path.join(d, "boot"), "--kernel-out", out, "--info", info],
                capture_output=True, text=True,
            )
            self.assertEqual(r.returncode, 0, r.stderr)
            with open(out, "rb") as f:
                self.assertEqual(f.read(), image)
            with open(info) as f:
                self.assertEqual(json.load(f)["format"], "efi-zboot+gzip")

    def test_missing_kernel_is_one_line(self):
        with tempfile.TemporaryDirectory() as d:
            entry = os.path.join(d, "entry.conf")
            with open(entry, "w") as f:
                f.write("linux /boot/ostree/x/vmlinuz\noptions rw\n")
            r = subprocess.run(
                [sys.executable, SCRIPT, "prepare", "--bls-entry", entry, "--boot-dir", d,
                 "--kernel-out", os.path.join(d, "I"), "--info", os.path.join(d, "j")],
                capture_output=True, text=True,
            )
            self.assertEqual(r.returncode, 1)
            self.assertIn("not found under", r.stderr)
            self.assertNotIn("Traceback", r.stderr)


if __name__ == "__main__":
    unittest.main()
