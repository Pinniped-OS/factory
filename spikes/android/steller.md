# Testing Steller

From an AOSP build of Steller to a picture in QEMU, and then on a machine.
The design is in [docs/android-seal.md](../../docs/android-seal.md); the
Android half is [Pinniped-OS/aosp](https://github.com/Pinniped-OS/aosp).

## Where this stands

Everything below is written. Not all of it has run, because nobody has
built the Android half yet: that needs a machine with about 400 GB of disk.

| Step | Run? |
|---|---|
| 1. Build the Android half | **No.** Mesa's part of it has, on its own, for both architectures. |
| 2. Assemble the bootc image | With Cuttlefish's Android in Steller's place: yes. With Steller's: no. |
| 3. Install to a disk image | The same. |
| 4. Boot in QEMU | The same, checked over the serial console. With a picture: no. |
| 5. Boot a machine | No. |

What the stand-in run covered, on x86_64 without KVM: an image built with
`PAYLOAD=cuttlefish HARDWARE=yes SELINUX=enforcing`, so with the firmware
and the driver loading a Steller image has, installed and booted.
`GPU=virtio boot-test.sh` passed: Android finished booting in 261 seconds,
enforcing, and `bootc status` named the image. The same disk attached as a
USB drive and as NVMe got as far as Android's init each time: the initramfs
found the drive's driver by itself, mounted the root and loaded about 150
modules. `PAYLOAD=steller` itself was built once, with Cuttlefish's Android
and an empty `fstab.steller` posing as Steller's, to see the build's own
steps through; that image was not booted. Not covered: aarch64 with `HARDWARE=yes`, any firmware actually
being loaded (QEMU's devices need none), `GPU=virgl` and `run-qemu.sh`
(this sandbox has no GPU for QEMU to render on), and everything that is
Steller's own.

So step 1 is the first real test, and expect it to fail a few times before
it passes: a module name, policy that doesn't compile, a HAL the framework
waits for. Step 4 is where the design's open question gets its answer:
whether `drm_hwcomposer`, minigbm and Mesa show a picture on a kernel
without Android's patches.

## 1. Build the Android half

On the builder, a machine with Docker and about 500 GB of disk, in a
checkout of `Pinniped-OS/aosp`
([what the builder needs](https://github.com/Pinniped-OS/aosp/blob/main/docs/builder.md)):

```sh
docker buildx build -f Containerfile --target android -t localhost/steller:a17 .
docker buildx build -f Containerfile --target base -t localhost/steller-base:a17 .
docker buildx build -f Containerfile --target hardware -t localhost/steller-hardware:a17 .
```

The first runs the build, hours long; the other two are further exports of
it. AOSP's checkout and build output stay in a cache on the builder, so
the next build does only what changed.

The build is `userdebug`, its default, and not `user`: the image's policy for bootc uses `su`'s domain,
and a first boot wants a root shell and a permissive switch.

Each partition is a layer of its own in these: `localhost/steller:a17` is
all of Android, and the other two are its halves, the base (system,
system_ext, product) and the hardware half (vendor).

**A smaller build.** The base half is generic AOSP, and AOSP's CI publishes
one. `--build-arg ONLY=hardware --target hardware` builds only the vendor
partition, and step 2 then takes the base from CI
(`android="$(spikes/android/import-cuttlefish.sh)"`, then
`ANDROID=localhost/aosp-cf-base:<tag>` and
`ANDROID_HARDWARE=localhost/steller-hardware:a17`). Neither that build nor
that pairing has run; [README.md](README.md#layers) has what has. The
price is the base's own choices: Cuttlefish's is a phone's, not the
tablet's that `device.mk` asks for.

The images are in the builder's Docker. To assemble on another
machine, `docker save` them there and `docker load` them here.

## 2. Assemble the image

In this repository, with a registry on the build host for the installer to
pull from (`docker run -d --name registry --network host registry:2`):

```sh
args=(--build-arg PAYLOAD=steller
      --build-arg ANDROID=localhost/steller:a17
      --build-arg KERNEL_RELEASE=44
      --build-arg SELINUX=permissive
      --build-arg EXTRA_KARGS="androidboot.steller.adb_tcp_port=5555")
docker build -f spikes/android/Containerfile --target bootc "${args[@]}" \
    -t localhost:5000/pinniped-os/steller:a17 .
docker build -f spikes/android/Containerfile --target linux "${args[@]}" \
    -t localhost/steller-installer:a17 .
docker push localhost:5000/pinniped-os/steller:a17
```

- `KERNEL_RELEASE=44` takes Fedora 44's kernel (6.19). Android 17's network
  eBPF loader refuses the 7.3 that Fedora 45 has; the patch that lifts that
  is not written.
- `SELINUX=permissive` for a first boot. The hardware layer's policy comes
  from a tree that only ever ran permissive. Read the denials
  (`dmesg | grep avc`), fix them in `steller/sepolicy` or
  `selinux/steller.cil`, then build `enforcing`.
- `EXTRA_KARGS` are kernel arguments. This one turns on adb over the
  network. A machine with a GPU adds its Vulkan driver here:
  `androidboot.hardware.vulkan=intel`, `radeon`, `freedreno`, `broadcom` or
  `panfrost`. Without one Android renders with GLES, which is enough.
- `PAYLOAD=steller` implies `HARDWARE=yes`: the image carries Fedora's
  firmware, and its initramfs loads a driver for every device it finds.

## 3. Install to a disk image

```sh
mkdir -p out
DISK_SIZE=32G TARGET_IMGREF=ghcr.io/pinniped-os/steller:a17 \
    spikes/android/install.sh localhost/steller-installer:a17 \
    docker://10.0.2.2:5000/pinniped-os/steller:a17 out/steller.raw out/install.log
```

`bootc install to-disk` runs in a VM, so nothing here needs root or touches
a real disk. The image is generic: it finds its root by partition type,
and boots anywhere UEFI does.

## 4. QEMU

```sh
spikes/android/run-qemu.sh out/steller.raw            # a window, and the console here
GPU=virgl spikes/android/boot-test.sh out/steller.raw # no window; checks and exits
adb connect 127.0.0.1:5555                            # with run-qemu.sh
```

Both give the guest a virtio GPU that renders on the host's GPU (virgl), so
the host needs working GL. That isn't optional yet: without a GPU, Mesa
renders in software, and the allocator can't make buffers for that on a
virtio GPU (it asks a render node for dumb buffers, which mainline
refuses). The fix is a patch to minigbm, not written.

What to look for on the serial console, in order:

| Line | Means |
|---|---|
| `pinniped-initramfs: mounted /dev/…, running bootc's root setup` | The initramfs found the root |
| `pinniped-initramfs: drivers loaded: N modules` | Hardware drivers are in |
| `SELinux:  policy capability …` | Android's init has the system and has loaded the policy |
| No `avc: denied … usr_t` after it | The policy loaded is the image's, with bootc's rules |
| A shell prompt | `userdebug` console; `getprop sys.boot_completed` should reach `1` |

When it doesn't get there:

| Symptom | Look at |
|---|---|
| Stops in the initramfs | Add `pinniped.shell` to the kernel command line (hold space at power-on for systemd-boot's menu, then `e`) for a shell before Android starts |
| `apexd` aborts | `logcat -b all -d \| grep apexd`: an APEX that fails to mount stops everything after it |
| Boot animation forever, or a black screen | `logcat -d \| grep -E 'SurfaceFlinger\|hwc\|minigbm\|EGL'`, `dumpsys SurfaceFlinger`, `ls -l /dev/dri`, `lsmod \| grep -E 'virtio_gpu\|i915\|amdgpu'` |
| `system_server` restarts | `logcat -d \| grep -E 'FATAL\|VINTF\|ServiceManager'`: usually a HAL it waits for |
| No network | `ip addr`, `logcat -d \| grep -E 'netd\|bpfloader'`; `bpfloader` refusing the kernel means the wrong `KERNEL_RELEASE` |

## 5. A machine

**This writes a whole drive. Check the device name twice.** A USB stick or
SSD of 32 GB or more works as well as an internal disk, and leaves the
machine's own alone.

Build step 2 again with the machine's Vulkan driver in `EXTRA_KARGS` if you
want Vulkan, then step 3, then:

```sh
sudo dd if=out/steller.raw of=/dev/sdX bs=4M conv=fsync status=progress
```

Boot it from the firmware's boot menu, with Secure Boot off: systemd-boot
here is unsigned. x86_64 PCs with Intel or AMD graphics are the ones to
try first. An Arm board also needs a kernel and firmware that boot it by
UEFI, which is the factory's platform work and not part of this.

What should work, if step 4 did: display, keyboard, mouse and touch,
Ethernet, and Wi-Fi for cards whose driver and firmware Fedora ships. What
won't yet:

- Sound beyond what AOSP's default audio HAL finds; Bluetooth; sensors;
  cameras; hardware video decoding.
- Suspend. The system holds a wake lock and stays on.
- AMD graphics for GL: `radeonsi` isn't in the Mesa build yet, so an AMD
  machine has Vulkan (`radv`) and nothing to composite with. Intel first.
- Devices plugged in later whose driver wasn't loaded at boot. Android's
  init turns the kernel's module loading off, so the initramfs loads
  drivers once, plus a fixed list for common USB devices.
- Updates: `bootc upgrade` works in the spike, but nothing publishes
  `ghcr.io/pinniped-os/steller`.
- A screen density that suits a phone or a high-DPI panel: it is fixed at
  160 dpi. `wm density 320` from a shell changes it.

## Back to Fedora

The disk is an ordinary bootc one. `bootc switch` to a Fedora seal from
Android's shell (`su 0 /usr/bin/pinniped-bootc switch …`) is what the spike
tested with Cuttlefish's Android, both ways; see [README.md](README.md).
