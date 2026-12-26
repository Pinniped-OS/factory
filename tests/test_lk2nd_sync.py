"""The lk2nd extlinux sync (system_files/platforms/apq8064/usr/libexec/pinniped-os/lk2nd-sync).

Each test builds a boot partition in a temporary directory with BLS entries
shaped like the ones bootc and ostree write, runs the script against it, and
reads the extlinux.conf back the way lk2nd does.

Fixture sources (read at these commits):
  bootc fb3813dc (2026-12-04), composefs backend:
    crates/lib/src/parsers/bls_config.rs:129-174  key order: title, version,
        linux, initrd, options, machine-id, sort-key, extra keys
    crates/lib/src/bootc_composefs/boot.rs:519-557  file names
        bootc_<os>-<version>-1.conf (primary) and -0.conf (secondary),
        sort-keys bootc-<os>-0 (primary) and bootc-<os>-1 (secondary)
    crates/lib/src/bootc_composefs/boot.rs:995-1006, composefs_consts.rs:51
        kernel at <prefix>/bootc_composefs-<digest>/vmlinuz and initrd
    crates/lib/src/bootc_composefs/boot.rs:1822-1865  upgrade writes
        loader/entries.staged; finalize.rs:209 swaps it in at shutdown
    docs/src/bootc-composefs.7.md  composefs.digest=v1-sha512-12:<digest>
    parsers/bls_config.rs:395-404  the "custom1 value1" unknown-key fixture
  ostree 91a4ea84 (2026-12-03), ostree backend:
    src/libostree/ostree-sysroot-deploy.c:1792-1810  ostree-<n>.conf
    ostree-sysroot-deploy.c:2028-2150  title "<PRETTY_NAME> (ostree:<idx>)",
        version n_deployments - index, linux/initrd/devicetree or fdtdir under
        /ostree/<os>-<bootcsum>/, options with ostree=/ostree/boot.N/...
    tests/test-no-initramfs.sh:79-83  devicetree key next to the kernel
  lk2nd 09fb57ef (2026-11-29): lk2nd/boot/extlinux.c parse_conf(),
    expand_conf(), choose_addrs().
"""

import importlib.machinery
import importlib.util
import gzip
import io
import os
import shutil
import sys
import tempfile
import threading
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
PLATFORM = ROOT / "system_files/platforms/apq8064"
SCRIPT = PLATFORM / "usr/libexec/pinniped-os/lk2nd-sync"
CONFIG = PLATFORM / "usr/lib/pinniped-os/lk2nd-sync.conf"
UNITS = PLATFORM / "usr/lib/systemd/system"
UNIT = UNITS / "pinniped-lk2nd-sync.service"
PATH_UNIT = UNITS / "pinniped-lk2nd-sync-entries.path"
PATH_SERVICE = UNITS / "pinniped-lk2nd-sync-entries.service"
ESP = PLATFORM / "usr/share/pinniped-os/lk2nd-sync/esp"

# Don't leave a __pycache__ next to the script in system_files.
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("lk2nd_sync", str(SCRIPT))
spec = importlib.util.spec_from_loader("lk2nd_sync", loader)
sync = importlib.util.module_from_spec(spec)
loader.exec_module(sync)
# Tests never read the real system's configuration.
sync.CONFIG_FILES = []

DTB = "qcom-apq8064-asus-nexus7-flo.dtb"
A, B, C = ("a" * 128, "b" * 128, "c" * 128)  # sha512 composefs digests
KVER = {A: "7.3.6-1-armmp", B: "7.3.7-1-armmp", C: "7.3.8-1-armmp"}


# What the paths in an entry start with: "/boot" when bootc's entries are on
# /boot, nothing when they are on an ESP and relative to its root.
ENTRY_ROOT = "/boot"


def composefs_entry(digest, version, sort_key, extra=""):
    """A type 1 entry in bootc's Display order (bls_config.rs:129-174)."""
    return (f"title Pinniped OS Monk {version}\n"
            f"version {version}\n"
            f"linux {ENTRY_ROOT}/bootc_composefs-{digest}/vmlinuz\n"
            f"initrd {ENTRY_ROOT}/bootc_composefs-{digest}/initrd\n"
            f"options root=UUID=0000-fixture rw composefs.digest=v1-sha512-12:{digest}\n"
            f"sort-key {sort_key}\n"
            f"{extra}")


class Case(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(lambda: shutil.rmtree(self.tmp))
        self.boot = self.tmp / "boot"          # bootc's /boot (BLS side)
        self.ext2 = self.tmp / "ext2"          # lk2nd's ext2 partition
        self.deploy = self.tmp / "deploy"      # mounted deployment roots
        self.sysroot = self.tmp / "booted"     # the booted deployment's /
        for path in (self.boot, self.ext2, self.deploy, self.sysroot):
            path.mkdir()
        self.cmdline = self.tmp / "cmdline"
        self.marker = self.tmp / "staged-deployment"
        self.settings = {
            "bls_dir": self.boot, "staged_marker": self.marker, "cmdline": self.cmdline,
            "booted_root": self.sysroot, "deployment_root": f"{self.deploy}/{{id}}",
            "extlinux_dir": self.ext2, "dtb": DTB, "window": "0x07c00000",
            "lock": self.tmp / "run/lk2nd-sync.lock",
        }

    # -- building the fixture ------------------------------------------

    def kernel_files(self, digest, size=4096):
        """bootc's copy of the kernel and initrd in /boot, and the
        deployment's own tree with the same kernel and its DTB."""
        kernel = f"zImage {KVER[digest]} ".encode() * (size // 20)
        directory = self.boot / f"bootc_composefs-{digest}"
        directory.mkdir(exist_ok=True)
        (directory / "vmlinuz").write_bytes(kernel)
        (directory / "initrd").write_bytes(f"initrd {digest[:4]}".encode() * 100)
        return kernel

    def deployment_tree(self, root, digest, kernel, dtb=True):
        modules = root / "usr/lib/modules" / KVER[digest]
        (modules / "dtb").mkdir(parents=True, exist_ok=True)
        (modules / "vmlinuz").write_bytes(kernel)
        if dtb:
            (modules / "dtb" / DTB).write_bytes(f"dtb for {KVER[digest]}".encode())

    def composefs(self, digest, mounted=True, booted=False, dtb=True, size=4096):
        kernel = self.kernel_files(digest, size)
        if booted:
            self.deployment_tree(self.sysroot, digest, kernel, dtb)
            self.cmdline.write_text(
                f"root=UUID=0000-fixture rw composefs.digest=v1-sha512-12:{digest}\n")
        if mounted:
            self.deployment_tree(self.deploy / digest, digest, kernel, dtb)

    def entries(self, files, directory="entries"):
        path = self.boot / "loader" / directory
        if path.exists():
            shutil.rmtree(path)
        path.mkdir(parents=True)
        for name, text in files.items():
            (path / name).write_text(text)

    def installed(self, digest):
        """Entries right after install: one primary entry."""
        self.entries({f"bootc_debian-{digest[:2]}-1.conf":
                      composefs_entry(digest, digest[:2], "bootc-debian-0")})

    def finalized(self, new, old):
        """Entries after an upgrade has been finalized, or after rollback."""
        self.entries({
            f"bootc_debian-{new[:2]}-1.conf": composefs_entry(new, new[:2], "bootc-debian-0"),
            f"bootc_debian-{old[:2]}-0.conf": composefs_entry(old, old[:2], "bootc-debian-1"),
        })

    # -- running and reading -------------------------------------------

    def run_sync(self, **overrides):
        settings = {**self.settings, **overrides}
        conf = self.tmp / "test.conf"
        conf.write_text("[lk2nd-sync]\n" + "".join(
            f"{key} = {value}\n" for key, value in settings.items()))
        err, out = io.StringIO(), io.StringIO()
        with redirect_stderr(err), redirect_stdout(out):
            code = sync.main(["--config", str(conf)])
        self.log = err.getvalue()
        return code

    def conf_text(self):
        return (self.ext2 / "extlinux/extlinux.conf").read_text()

    def boots(self):
        """What lk2nd would boot: its label, and the bytes of each file."""
        default, labels = sync.lk2nd_parse(self.conf_text())
        self.assertIsNotNone(default)
        self.assertTrue(sync.label_is_bootable(default, self.ext2), self.conf_text())
        read = lambda key: (self.ext2 / default[key].lstrip("/")).read_bytes()
        return default, labels, read

    def sets(self):
        return sorted(p.name for p in (self.ext2 / "lk2nd").iterdir())


class Composefs(Case):
    def test_first_boot_renders_the_booted_entry(self):
        self.composefs(A, mounted=False, booted=True)
        self.installed(A)
        self.assertEqual(self.run_sync(), 0, self.log)
        default, labels, read = self.boots()
        self.assertEqual(len(labels), 1)
        self.assertEqual(read("linux"), (self.boot / f"bootc_composefs-{A}/vmlinuz").read_bytes())
        self.assertEqual(read("initrd"), (self.boot / f"bootc_composefs-{A}/initrd").read_bytes())
        self.assertEqual(read("fdt"), f"dtb for {KVER[A]}".encode())
        self.assertIn(f"composefs.digest=v1-sha512-12:{A}", default["append"])
        self.assertTrue(default["fdt"].endswith("/" + DTB))
        # lk2nd needs the default label first and a newline at the end.
        text = self.conf_text()
        self.assertTrue(text.endswith("\n"))
        first_label = next(l for l in text.splitlines() if l.startswith("label "))
        self.assertEqual(first_label, f"label {default['label']}")

    def test_running_twice_changes_nothing(self):
        self.composefs(A, mounted=False, booted=True)
        self.installed(A)
        self.assertEqual(self.run_sync(), 0)
        before = self.conf_text()
        mtime = (self.ext2 / "extlinux/extlinux.conf").stat().st_mtime_ns
        self.assertEqual(self.run_sync(), 0)
        self.assertEqual(self.conf_text(), before)
        self.assertEqual((self.ext2 / "extlinux/extlinux.conf").stat().st_mtime_ns, mtime)
        self.assertIn("up to date", self.log)

    def test_upgrade_then_rollback_then_upgrade(self):
        self.composefs(A, booted=True)
        self.installed(A)
        self.assertEqual(self.run_sync(), 0)
        set_a = self.sets()

        # bootc upgrade to B, finalized at shutdown: B primary, A secondary.
        self.composefs(B)
        self.finalized(B, A)
        self.assertEqual(self.run_sync(), 0, self.log)
        default, labels, read = self.boots()
        self.assertEqual(read("fdt"), f"dtb for {KVER[B]}".encode())
        self.assertEqual(len(labels), 2)
        self.assertEqual(sync.set_of(labels[1], "lk2nd"), set_a[0])
        self.assertTrue(sync.label_is_bootable(labels[1], self.ext2))
        self.assertEqual(len(self.sets()), 2)

        # bootc rollback: A primary again (rollback.rs swaps at once).
        self.finalized(A, B)
        self.assertEqual(self.run_sync(), 0, self.log)
        default, labels, read = self.boots()
        self.assertEqual(read("fdt"), f"dtb for {KVER[A]}".encode())
        self.assertEqual(sync.set_of(default, "lk2nd"), set_a[0])
        self.assertEqual(len(self.sets()), 2)

        # Upgrade to C: C boots, A is the rollback, B is removed.
        self.composefs(C)
        self.finalized(C, A)
        self.assertEqual(self.run_sync(), 0, self.log)
        default, labels, read = self.boots()
        self.assertEqual(read("fdt"), f"dtb for {KVER[C]}".encode())
        self.assertEqual(sync.set_of(labels[1], "lk2nd"), set_a[0])
        self.assertEqual(len(self.sets()), 2)

    def test_rollback_uses_the_kept_set_when_its_tree_is_not_mounted(self):
        # On a device only the booted deployment's tree is mounted. After an
        # upgrade to B has booted, rollback makes A primary; A's DTB must
        # come from the set kept for it.
        self.composefs(A, booted=True)
        self.installed(A)
        self.assertEqual(self.run_sync(), 0)
        self.composefs(B)
        self.finalized(B, A)
        self.assertEqual(self.run_sync(), 0, self.log)
        # Now booted into B, with nothing else mounted.
        shutil.rmtree(self.sysroot)
        self.sysroot.mkdir()
        self.deployment_tree(self.sysroot, B, (self.boot / f"bootc_composefs-{B}/vmlinuz").read_bytes())
        self.cmdline.write_text(f"root=UUID=0000-fixture rw composefs.digest=v1-sha512-12:{B}\n")
        self.finalized(A, B)
        self.assertEqual(self.run_sync(deployment_root=""), 0, self.log)
        self.assertIn("using the DTB kept", self.log)
        default, labels, read = self.boots()
        self.assertEqual(read("fdt"), f"dtb for {KVER[A]}".encode())
        self.assertIn(f"v1-sha512-12:{A}", default["append"])
        self.assertIn(f"v1-sha512-12:{B}", labels[1]["append"])

        # A kept set with another initramfs is not used.
        (self.boot / f"bootc_composefs-{A}/initrd").write_bytes(b"rebuilt initrd")
        self.finalized(B, A)
        self.assertEqual(self.run_sync(deployment_root=""), 0, self.log)
        self.finalized(A, B)
        self.assertEqual(self.run_sync(deployment_root=""), 1)
        self.assertIn("can't be found", self.log)

    def test_upgrade_with_the_same_kernel_keeps_both_labels(self):
        # bootc reuses one kernel dir when vmlinuz and initrd are identical
        # (boot.rs find_vmlinuz_initrd_duplicate); only options differ.
        self.composefs(A, booted=True)
        self.installed(A)
        self.assertEqual(self.run_sync(), 0)
        kernel = (self.boot / f"bootc_composefs-{A}/vmlinuz").read_bytes()
        KVER[B] = KVER[A]
        self.addCleanup(KVER.__setitem__, B, "7.3.7-1-armmp")
        self.deployment_tree(self.deploy / B, B, kernel)
        shared = lambda d, v, k: composefs_entry(d, v, k).replace(
            f"bootc_composefs-{d}/", f"bootc_composefs-{A}/")
        self.entries({"bootc_debian-bb-1.conf": shared(B, "bb", "bootc-debian-0"),
                      "bootc_debian-aa-0.conf": shared(A, "aa", "bootc-debian-1")})
        self.assertEqual(self.run_sync(), 0, self.log)
        default, labels, _ = self.boots()
        self.assertEqual(len(self.sets()), 1)
        self.assertEqual(len(labels), 2)
        self.assertIn(f"v1-sha512-12:{B}", default["append"])
        self.assertIn(f"v1-sha512-12:{A}", labels[1]["append"])

        # Rollback swaps them.
        self.entries({"bootc_debian-aa-1.conf": shared(A, "aa", "bootc-debian-0"),
                      "bootc_debian-bb-0.conf": shared(B, "bb", "bootc-debian-1")})
        self.assertEqual(self.run_sync(), 0, self.log)
        default, labels, _ = self.boots()
        self.assertIn(f"v1-sha512-12:{A}", default["append"])
        self.assertIn(f"v1-sha512-12:{B}", labels[1]["append"])
        self.assertEqual(len(self.sets()), 1)

    def test_missing_dtb_leaves_the_boot_entry_alone(self):
        self.composefs(A, booted=True)
        self.installed(A)
        self.assertEqual(self.run_sync(), 0)
        before, sets = self.conf_text(), self.sets()

        # The new deployment's tree is not mounted: no way to find its DTB.
        self.composefs(B, mounted=False)
        self.finalized(B, A)
        self.assertEqual(self.run_sync(), 1)
        self.assertIn("can't be found", self.log)
        self.assertEqual(self.conf_text(), before)
        self.assertEqual(self.sets(), sets)

        # Mounted, but the kernel ships no such DTB.
        self.composefs(B, dtb=False)
        self.assertEqual(self.run_sync(), 1)
        self.assertIn(f"has no {DTB}", self.log)
        self.assertEqual(self.conf_text(), before)

    def test_dtb_must_come_from_the_same_kernel(self):
        self.composefs(A, booted=True)
        self.composefs(B)
        self.finalized(B, A)
        # Replace B's tree with A's kernel: no vmlinuz matches B's.
        shutil.rmtree(self.deploy / B)
        kernel = (self.boot / f"bootc_composefs-{A}/vmlinuz").read_bytes()
        modules = self.deploy / B / "usr/lib/modules" / KVER[A]
        (modules / "dtb").mkdir(parents=True)
        (modules / "vmlinuz").write_bytes(kernel)
        (modules / "dtb" / DTB).write_bytes(b"wrong")
        self.assertEqual(self.run_sync(), 1)
        self.assertIn("matches", self.log)

    def test_oversized_set_is_refused(self):
        self.composefs(A, booted=True)
        self.installed(A)
        self.assertEqual(self.run_sync(), 0)
        before, sets = self.conf_text(), self.sets()
        self.composefs(B, size=400_000)
        self.finalized(B, A)
        self.assertEqual(self.run_sync(window="256K"), 1)
        self.assertIn("larger than", self.log)
        self.assertEqual(self.conf_text(), before)
        self.assertEqual(self.sets(), sets)

    def test_window_uses_lk2nd_layout_not_just_the_sum(self):
        # The files add up to less than 3 MiB, but the 2 MiB DTB area and
        # the initramfs below the kernel leave too little room.
        self.composefs(A, booted=True, size=1_200_000)
        self.installed(A)
        self.assertEqual(self.run_sync(window="3M"), 1)
        self.assertIn("only", self.log)
        self.assertEqual(self.run_sync(window="4M"), 0, self.log)
        self.assertEqual(self.run_sync(window="4M", headroom="2M"), 1)

    def test_a_kernel_with_gzip_magic_that_is_not_gzip_is_refused(self):
        # What a random fixture kernel hit once in CI: the two magic bytes
        # and then nothing gzip can read.
        with tempfile.TemporaryDirectory() as tmp:
            kernel = Path(tmp) / "vmlinuz"
            kernel.write_bytes(b"\x1f\x8b" + bytes(64))
            with self.assertRaises(sync.Refuse) as raised:
                sync.kernel_load_size(kernel)
            self.assertIn("does not decompress", str(raised.exception))
            kernel.write_bytes(gzip.compress(bytes(100)))
            self.assertEqual(sync.kernel_load_size(kernel), 112)

    def test_interrupted_run_keeps_the_old_entry_and_finishes_next_time(self):
        self.composefs(A, booted=True)
        self.installed(A)
        self.assertEqual(self.run_sync(), 0)
        before = self.conf_text()

        self.composefs(B)
        self.finalized(B, A)
        real_rename = os.rename

        def power_cut(src, dst):
            if str(dst).endswith("extlinux.conf"):
                raise KeyboardInterrupt("power cut")
            return real_rename(src, dst)

        with mock.patch.object(sync.os, "rename", power_cut):
            with self.assertRaises(KeyboardInterrupt):
                self.run_sync()
        # New files are on disk, the old config still names a whole set.
        self.assertEqual(self.conf_text(), before)
        self.assertEqual(len(self.sets()), 2)
        default, _, read = self.boots()
        self.assertEqual(read("fdt"), f"dtb for {KVER[A]}".encode())

        self.assertEqual(self.run_sync(), 0, self.log)
        default, labels, read = self.boots()
        self.assertEqual(read("fdt"), f"dtb for {KVER[B]}".encode())
        self.assertFalse((self.ext2 / "extlinux/extlinux.conf.tmp").exists())

    def test_half_copied_set_is_rewritten(self):
        self.composefs(A, booted=True)
        self.installed(A)
        self.assertEqual(self.run_sync(), 0)
        default, _, _ = self.boots()
        (self.ext2 / default["linux"].lstrip("/")).write_bytes(b"truncated")
        (self.ext2 / "lk2nd/.deadbeef.tmp").mkdir()
        self.assertEqual(self.run_sync(), 0)
        _, _, read = self.boots()
        self.assertEqual(read("linux"), (self.boot / f"bootc_composefs-{A}/vmlinuz").read_bytes())
        self.assertNotIn(".deadbeef.tmp", self.sets())

    def test_unknown_key_is_ignored_with_a_warning(self):
        self.composefs(A, booted=True)
        self.entries({"bootc_debian-aa-1.conf":
                      composefs_entry(A, "aa", "bootc-debian-0", "custom1 value1\n")})
        self.assertEqual(self.run_sync(), 0)
        self.assertIn("ignoring unknown key 'custom1'", self.log)
        self.assertNotIn("custom1", self.conf_text())

    def test_entries_lk2nd_cannot_boot_are_refused(self):
        self.composefs(A, booted=True)
        for extra in ("initrd /boot/extra.img\n", "devicetree-overlay /x.dtbo\n"):
            self.entries({"bootc_debian-aa-1.conf":
                          composefs_entry(A, "aa", "bootc-debian-0", extra)})
            self.assertEqual(self.run_sync(), 1, extra)
        self.entries({"bootc_debian-aa-1.conf":
                      "title UKI\nversion aa\nuki /EFI/Linux/bootc/x.efi\nsort-key bootc-debian-0\n"})
        self.assertEqual(self.run_sync(), 1)

    def test_staged_entries(self):
        self.composefs(A, booted=True)
        self.composefs(B)
        self.installed(A)
        # After `bootc upgrade`, before finalize (boot.rs:1828-1860).
        self.entries({
            f"bootc_debian-bb-1.conf": composefs_entry(B, "bb", "bootc-debian-0"),
            f"bootc_debian-aa-0.conf": composefs_entry(A, "aa", "bootc-debian-1"),
        }, directory="entries.staged")
        # Default: staged entries are not used.
        self.assertEqual(self.run_sync(), 0)
        self.assertEqual(self.boots()[2]("fdt"), f"dtb for {KVER[A]}".encode())
        # staged = yes, but no marker: a stale entries.staged from an
        # interrupted upgrade (update.rs:145-156) is ignored.
        self.assertEqual(self.run_sync(staged="yes"), 0)
        self.assertEqual(self.boots()[2]("fdt"), f"dtb for {KVER[A]}".encode())
        self.marker.write_text("{}")
        self.assertEqual(self.run_sync(staged="yes"), 0)
        self.assertEqual(self.boots()[2]("fdt"), f"dtb for {KVER[B]}".encode())

    def test_runs_wait_for_the_lock(self):
        # The path unit's run and the shutdown run must not interleave.
        self.composefs(A, booted=True)
        self.installed(A)
        held = sync.locked(self.settings["lock"])
        result = {}
        worker = threading.Thread(target=lambda: result.setdefault("code", self.run_sync()))
        worker.start()
        worker.join(0.5)
        self.assertTrue(worker.is_alive(), "the run did not wait for the lock")
        self.assertFalse((self.ext2 / "extlinux/extlinux.conf").exists())
        held.close()
        worker.join(10)
        self.assertEqual(result.get("code"), 0)
        self.assertEqual(self.boots()[2]("fdt"), f"dtb for {KVER[A]}".encode())

    def test_no_entries_or_ambiguous_default(self):
        self.assertEqual(self.run_sync(), 1)
        self.composefs(A, booted=True)
        self.entries({"one.conf": composefs_entry(A, "aa", "x"),
                      "two.conf": composefs_entry(A, "aa", "y")})
        self.assertEqual(self.run_sync(), 1)
        self.assertIn("can't tell", self.log)
        self.assertFalse((self.ext2 / "extlinux/extlinux.conf").exists())


class ComposefsOnEsp(Composefs):
    """Every composefs test again with bootc's entries on a vfat ESP.

    bootc's composefs backend writes the kernel, initramfs and entries to
    the ESP and leaves the ext2 /boot empty (factory#335). The entry paths
    are relative to the ESP root, and bls_dir names where the ESP is mounted.
    A decoy loader on the ext2 partition, which names the wrong deployment,
    shows that the script reads the ESP and not /boot.
    """

    def setUp(self):
        global ENTRY_ROOT
        super().setUp()
        ENTRY_ROOT = ""
        self.addCleanup(lambda: globals().update(ENTRY_ROOT="/boot"))
        self.boot = self.tmp / "esp"
        self.boot.mkdir()
        self.settings["bls_dir"] = self.boot
        decoy = self.ext2 / "loader/entries"
        decoy.mkdir(parents=True)
        (decoy / "bootc_debian-cc-1.conf").write_text(
            composefs_entry(C, "cc", "bootc-debian-0"))

    def test_entries_come_from_the_esp_not_boot(self):
        self.composefs(A, booted=True)
        self.installed(A)
        self.assertEqual(self.run_sync(), 0)
        self.assertEqual(self.boots()[2]("linux"), self.boot.joinpath(
            f"bootc_composefs-{A}/vmlinuz").read_bytes())
        self.assertNotIn(KVER[C], self.conf_text())
        self.assertIn(f"composefs.digest=v1-sha512-12:{A}", self.conf_text())

    def test_paths_with_a_boot_prefix_still_resolve_on_the_esp(self):
        # An entry that names /boot/... when the file is at the ESP's root.
        global ENTRY_ROOT
        ENTRY_ROOT = "/boot"
        self.composefs(A, booted=True)
        self.installed(A)
        self.assertEqual(self.run_sync(), 0)
        self.assertEqual(self.boots()[2]("linux"), self.boot.joinpath(
            f"bootc_composefs-{A}/vmlinuz").read_bytes())

    def test_an_unmounted_esp_is_refused_and_named(self):
        self.composefs(A, booted=True)
        self.installed(A)
        self.assertEqual(self.run_sync(bls_dir=self.tmp / "not-mounted"), 1)
        self.assertIn("is the partition", self.log.replace("\n", " "))
        self.assertIn("mounted", self.log)
        self.assertFalse((self.ext2 / "extlinux/extlinux.conf").exists())


class Ostree(Case):
    def ostree_tree(self, csum, kver, dtb_mode):
        directory = self.boot / f"ostree/default-{csum}"
        directory.mkdir(parents=True)
        (directory / f"vmlinuz-{kver}").write_bytes(f"kernel {kver}".encode() * 50)
        (directory / f"initramfs-{kver}.img").write_bytes(f"initramfs {kver}".encode())
        if dtb_mode == "devicetree":
            (directory / f"devicetree-{kver}").write_bytes(f"dt {kver}".encode())
            return f"devicetree /ostree/default-{csum}/devicetree-{kver}\n"
        (directory / "dtb/qcom").mkdir(parents=True)
        (directory / "dtb/qcom" / DTB).write_bytes(f"dt {kver}".encode())
        return f"fdtdir /ostree/default-{csum}/dtb\n"

    def ostree_entry(self, index, n, csum, kver, dt_line):
        return (f"title Pinniped OS 45 (ostree:{index})\n"
                f"version {n - index}\n"
                f"linux /ostree/default-{csum}/vmlinuz-{kver}\n"
                f"initrd /ostree/default-{csum}/initramfs-{kver}.img\n"
                + dt_line +
                f"options root=UUID=0000-fixture rw ostree=/ostree/boot.1/default/{csum}/0\n")

    def test_devicetree_and_fdtdir_through_the_loader_symlink(self):
        old = self.ostree_tree("1" * 64, "7.3.6", "devicetree")
        new = self.ostree_tree("2" * 64, "7.3.7", "fdtdir")
        entries = self.boot / "loader.1/entries"
        entries.mkdir(parents=True)
        (self.boot / "loader").symlink_to("loader.1")
        (entries / "ostree-2.conf").write_text(self.ostree_entry(0, 2, "2" * 64, "7.3.7", new))
        (entries / "ostree-1.conf").write_text(self.ostree_entry(1, 2, "1" * 64, "7.3.6", old))
        self.assertEqual(self.run_sync(), 0, self.log)
        default, _, read = self.boots()
        self.assertEqual(read("fdt"), b"dt 7.3.7")
        self.assertIn("ostree=/ostree/boot.1/default/", default["append"])

        (entries / "ostree-2.conf").write_text(self.ostree_entry(0, 2, "1" * 64, "7.3.6", old))
        (entries / "ostree-1.conf").write_text(self.ostree_entry(1, 2, "2" * 64, "7.3.7", new))
        self.assertEqual(self.run_sync(), 0, self.log)
        self.assertEqual(self.boots()[2]("fdt"), b"dt 7.3.6")


class Lk2ndParser(unittest.TestCase):
    def test_default_falls_back_to_the_first_label(self):
        default, labels = sync.lk2nd_parse("default nope\nlabel one\n linux /a\nlabel two\n")
        self.assertEqual(default["label"], "one")
        self.assertEqual(len(labels), 2)

    def test_commands_ignore_case_and_aliases(self):
        default, _ = sync.lk2nd_parse(
            "DEFAULT x\nLABEL x\n\tKERNEL /k\n\tDevicetree /d\n\tappend a=b c\n")
        self.assertEqual((default["linux"], default["fdt"], default["append"]), ("/k", "/d", "a=b c"))

    def test_a_command_without_value_ends_parsing(self):
        # parse_command() returns -1 on a bare command, which stops the loop.
        default, _ = sync.lk2nd_parse("label x\n linux /k\n append\n fdt /d\n")
        self.assertNotIn("fdt", default)

    def test_render_never_writes_an_empty_value(self):
        text = sync.render([{"label": "x", "linux": "/k", "fdt": "/d", "append": ""}])
        self.assertNotRegex(text, r"(?m)^\s*\w+\s*$")


class Shipped(unittest.TestCase):
    def test_config_parses(self):
        with mock.patch.object(sync, "CONFIG_FILES", [str(CONFIG)]):
            config = sync.load_config([])
        self.assertEqual(config["window"], 0x07C00000)
        self.assertFalse(config["staged"])
        self.assertEqual(config["dtb"], DTB)

    def test_sizes(self):
        self.assertEqual(sync.parse_size("50M"), 50 * 1024 * 1024)
        self.assertEqual(sync.parse_size("0x03200000"), 50 * 1024 * 1024)
        self.assertEqual(sync.parse_size("124MiB"), 0x07C00000)

    def test_missing_window_is_a_config_error(self):
        err = io.StringIO()
        with tempfile.NamedTemporaryFile("w", suffix=".conf") as conf, redirect_stderr(err):
            conf.write("[lk2nd-sync]\ndtb = x.dtb\n")
            conf.flush()
            self.assertEqual(sync.main(["--config", conf.name]), 2)

    def test_unit_runs_after_finalize_at_shutdown(self):
        text = UNIT.read_text()
        self.assertIn("Before=bootc-finalize-staged.service ostree-finalize-staged.service", text)
        self.assertIn("ExecStop=/usr/libexec/pinniped-os/lk2nd-sync", text)
        self.assertIn("ExecStart=-/usr/libexec/pinniped-os/lk2nd-sync", text)
        self.assertIn("RemainAfterExit=yes", text)

    def test_path_unit_watches_the_entries_not_its_own_output(self):
        # composefs rollback rename-exchanges loader/entries and
        # loader/entries.staged inside /boot/loader (rollback.rs).
        text = PATH_UNIT.read_text()
        self.assertIn("PathChanged=/boot/loader\n", text)
        self.assertIn("Unit=pinniped-lk2nd-sync-entries.service", text)
        with mock.patch.object(sync, "CONFIG_FILES", [str(CONFIG)]):
            shipped = sync.load_config([])
        watched = Path("/boot/loader")
        for written in (Path(shipped["extlinux_dir"]) / "extlinux",
                        Path(shipped["extlinux_dir"]) / shipped["sets_dir"]):
            self.assertNotEqual(watched, written)
            self.assertNotIn(watched, written.parents)
        self.assertEqual(Path(shipped["bls_dir"]) / "loader", watched)

    def test_esp_profile_agrees_with_itself(self):
        # bls_dir, the watched directory and the mount the units wait for
        # must all name the same ESP, or a rollback never reaches lk2nd.
        with mock.patch.object(sync, "CONFIG_FILES", [str(CONFIG), str(ESP / "lk2nd-sync.conf")]):
            config = sync.load_config([])
        esp = Path(config["bls_dir"])
        self.assertNotEqual(esp, Path("/boot"))
        self.assertEqual(Path(config["bls_path_root"]), esp)
        # Still the ext2 partition lk2nd reads, and still not what is watched.
        self.assertEqual(config["extlinux_dir"], "/boot")
        watch = (ESP / "pinniped-lk2nd-sync-entries.path.d/esp.conf").read_text()
        self.assertEqual([l for l in watch.splitlines() if l.startswith("PathChanged=")],
                         ["PathChanged=", f"PathChanged={esp}/loader"])
        for drop_in in ("pinniped-lk2nd-sync-entries.path.d", "pinniped-lk2nd-sync-entries.service.d",
                        "pinniped-lk2nd-sync.service.d"):
            self.assertIn(f"RequiresMountsFor={esp}\n", (ESP / drop_in / "esp.conf").read_text())

    def test_default_units_still_use_boot(self):
        # The ostree backend keeps its entries in /boot/loader.
        for unit in (UNIT, PATH_UNIT, PATH_SERVICE):
            self.assertIn("RequiresMountsFor=/boot\n", unit.read_text())
        with mock.patch.object(sync, "CONFIG_FILES", [str(CONFIG)]):
            self.assertEqual(sync.load_config([])["bls_dir"], "/boot")

    def test_path_service_is_a_plain_oneshot(self):
        # A RemainAfterExit unit stays active, and starting it again from
        # the path unit would do nothing.
        text = PATH_SERVICE.read_text()
        self.assertIn("Type=oneshot", text)
        self.assertNotIn("RemainAfterExit", text)
        self.assertIn("ExecStart=/usr/libexec/pinniped-os/lk2nd-sync", text)
        self.assertIn("WantedBy=bootc-status-updated.target", text)

    def test_script_is_executable(self):
        self.assertTrue(os.access(SCRIPT, os.X_OK))


if __name__ == "__main__":
    unittest.main()
