"""A QEMU guest driven over a serial shell and QMP (test helper)."""
import json
import os
import re
import socket
import subprocess
import threading
import time

KERNEL_ARGS = ("root=/dev/vda rw console=tty0 console=ttyS0 loglevel=3 selinux=0 "
               "systemd.firstboot=off systemd.show_status=0 i8042.nokbd i8042.noaux")


class Guest:
    def __init__(self, work, tag, devices=(), kernel_extra="", kernel="fedora"):
        self.work, self.tag = work, tag
        self.out = os.path.join(work, "out")
        self.ser_path = f"/tmp/ser-{tag}.sock"
        self.qmp_path = f"/tmp/qmp-{tag}.sock"
        for p in (self.ser_path, self.qmp_path):
            if os.path.exists(p):
                os.unlink(p)
        cmd = ["qemu-system-x86_64", "-machine", "q35", "-m", "2048", "-smp", "2",
               "-accel", "tcg", "-nodefaults", "-display", "none",
               "-kernel", os.path.join(work, "vmlinuz" if kernel == "fedora" else "vmlinuz-debian"),
               "-append", (KERNEL_ARGS + " " + kernel_extra).strip(),
               "-drive", f"file={work}/disk.img,if=virtio,format=raw,snapshot=on",
               "-device", "bochs-display,id=video0",
               "-chardev", f"socket,id=s0,path={self.ser_path},server=on,wait=off",
               "-serial", "chardev:s0",
               "-qmp", f"unix:{self.qmp_path},server=on,wait=off"]
        if kernel == "debian":
            cmd += ["-initrd", os.path.join(work, "initrd-debian.img")]
        for n in range(1, 7):
            cmd += ["-device", f"pcie-root-port,id=rp{n},chassis={n},slot={n}"]
        for dev in devices:
            cmd += ["-device", dev]
        self.proc = subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        self.log = open(os.path.join(self.out, f"serial-{tag}.log"), "wb")
        self.buf = b""
        self.lock = threading.Lock()
        self.ser = self._connect(self.ser_path)
        threading.Thread(target=self._pump, daemon=True).start()
        self.qmp = self._connect(self.qmp_path)
        self.qf = self.qmp.makefile("rw")
        self.qf.readline()
        self.command("qmp_capabilities")
        self.n = 0

    def _connect(self, path):
        for _ in range(100):
            if self.proc.poll() is not None:
                raise RuntimeError("qemu exited: " + self.proc.stderr.read().decode())
            try:
                s = socket.socket(socket.AF_UNIX)
                s.connect(path)
                return s
            except OSError:
                time.sleep(0.2)
        raise RuntimeError("cannot connect to " + path)

    def _pump(self):
        while True:
            try:
                data = self.ser.recv(4096)
            except OSError:
                return
            if not data:
                return
            self.log.write(data)
            self.log.flush()
            with self.lock:
                self.buf += data

    def command(self, name, **args):
        self.qf.write(json.dumps({"execute": name, "arguments": args}) + "\n")
        self.qf.flush()
        while True:
            line = json.loads(self.qf.readline())
            if "return" in line:
                return line["return"]
            if "error" in line:
                raise RuntimeError(f"{name}: {line['error']}")

    def wait_for(self, pattern, timeout):
        end = time.time() + timeout
        rx = re.compile(pattern.encode() if isinstance(pattern, str) else pattern)
        while time.time() < end:
            with self.lock:
                m = rx.search(self.buf)
                if m:
                    out, self.buf = self.buf[:m.end()], self.buf[m.end():]
                    return out.decode(errors="replace")
            if self.proc.poll() is not None:
                raise RuntimeError("qemu exited: " + self.proc.stderr.read().decode())
            time.sleep(0.1)
        raise TimeoutError(f"timeout waiting for {pattern!r}; got {self.buf[-300:]!r}")

    def boot(self, timeout=900, wait_fb=True):
        # The shell service prints nothing until it has a prompt; poke it.
        end = time.time() + timeout
        while time.time() < end:
            self.ser.send(b"\necho __READY__$((6*7))\n")
            try:
                self.wait_for(r"__READY__42", 8)
                break
            except TimeoutError:
                continue
        else:
            raise TimeoutError("guest did not boot")
        self.sh("stty -echo; PS1=''; export LC_ALL=C TERM=dumb")
        if wait_fb:
            # The display driver is a module and loads after the shell is up.
            self.sh("systemctl is-system-running --wait; for i in $(seq 300); do "
                    "test -e /dev/fb0 && break; sleep 1; done; test -e /dev/fb0", timeout=420, check=True)

    def sh(self, cmd, timeout=120, check=False):
        """Run cmd in the guest shell. Returns (rc, output)."""
        self.n += 1
        tag = f"__END{self.n}__"
        with self.lock:
            self.buf = b""
        self.ser.send((f"{{ {cmd} ; }} 2>&1; printf '{tag}%s\\n' $?\n").encode())
        out = self.wait_for(tag + r"\d+", timeout)
        rc = int(out.rsplit(tag, 1)[1])
        text = out.rsplit(tag, 1)[0].replace("\r", "")
        if check and rc:
            raise RuntimeError(f"{cmd!r} failed ({rc}): {text}")
        return rc, text.strip()

    def device_add(self, **kw):
        self.command("device_add", **kw)

    def device_del(self, ident):
        self.command("device_del", id=ident)

    def screendump(self, name):
        path = os.path.join(self.out, f"{self.tag}-{name}.ppm")
        self.command("screendump", filename=path)
        return path

    def close(self):
        self.proc.kill()
        self.proc.wait()
