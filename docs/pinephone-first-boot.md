# PinePhone: first boot from microSD (runbook)

For factory#251. **Nothing in this file has been run.** It is the list of steps
Kepler does by hand, in order, with the commands ready. The image and its checks
are in [`spikes/pinephone/`](../spikes/pinephone/README.md) (factory#250). Every
step that boots code on the phone needs Kepler's explicit OK first.

## What this tests

That the phone's boot ROM runs Fedora's U-Boot from a microSD card at 128 KiB
(factory#250 could only test the flow after U-Boot, on QEMU), that U-Boot picks
the right device tree for the board revision, and that the generic `monk:45`
kernel comes up on the PinePhone's own device tree. Then, once that works,
it installs the image to the eMMC, replacing the Mobian that is there. Before
anything is written the eMMC is imaged read-only (Step 3), so there is a way
back. The card boots first, so a bad eMMC install can always be recovered by
booting from a card.

## Before starting: what you need

| Item | Why | Notes |
|---|---|---|
| The PinePhone's revision (1.0, 1.1 or 1.2) | U-Boot picks the 1.1 or 1.2 tree from GPIO PL6; the check afterwards compares against it | Printed on the mainboard, under the back cover and battery. Take a photo. Not verified from here: look for the text on the board itself. |
| A **spare microSD card**, 16 GB or larger | Holds the test image, which is 8 GiB: an "8 GB" card is too small. Nothing on it is kept. | Not the card with anything you want. |
| A **3.3 V serial adapter and the PinePhone's headphone-jack serial cable** | The only console before the display works | 115200 8N1. The UART is on the headphone jack and is switched on with the mainboard's headphone/UART switch (the last of the six); the Pine64 wiki documents the switch and the jack's wiring, which I could not read from here: follow it, not me. Never a 5 V adapter. |
| A second computer with a microSD slot | Writes the card, runs the serial terminal | Linux commands below. |
| A charged battery | The phone has been charging with a dead battery | Not verified whether it boots on USB power alone; let it charge first. |
| Somewhere to put a ~16 GB eMMC image | The backup | A USB drive on the dock, or another computer over SSH. |

## Step 1: read the phone (no power-on)

1. Look at the mainboard under the back cover and battery, photograph the
   revision text, and note the position of the six switches (all of this with
   the phone off and unplugged).
2. Say what you read. That is the revision U-Boot's answer is compared against.
3. If the board has no printing (Kepler's phone has none under the battery),
   do not hunt for it. Use what the purchase says (edition, order, box), and
   otherwise the revision is read in Step 4 from U-Boot's own output and from
   the kernel's `/proc/device-tree/model` once the card image boots. That
   compares U-Boot's pick with nothing, so a wrong pick would not show; the
   check that matters is that the board's peripherals work on the chosen tree.

## Step 2: get the image onto the microSD card (on the computer)

Build or download `pinephone.raw` from the `pinephone` workflow's run (the
`image` job builds it; a downloadable copy is not published yet: `build-image.sh`
makes it, see the README).

Find the card, and check it is the card:

```bash
lsblk -o NAME,SIZE,MODEL,TRAN,RM
```

Write it (replace `/dev/sdX` with the whole card, no partition number), then
verify the firmware is where the boot ROM looks:

```bash
sudo dd if=pinephone.raw of=/dev/sdX bs=4M conv=fsync status=progress
sudo ALLOW_BLOCK_DEVICE=1 spikes/pinephone/write-firmware.sh --check /dev/sdX u-boot-sunxi-with-spl.bin
```

Do not unmount-and-eject before `sync`.

## Step 3: image the eMMC, read-only

This needs a system running from a microSD card. Two ways, in order of
preference. Either way the phone boots something from the card, so **this step
needs Kepler's OK in chat for the image chosen.**

- A known-good SD image Kepler already trusts (the one from Pine64, or
  postmarketOS), and nothing from this project: that tests nothing of ours and
  keeps the backup independent of it.
- Or the image from Step 2, only after the serial capture in Step 4 shows it
  comes up.

On the phone (over serial or SSH), first find the eMMC. On the PinePhone the
microSD card is normally `mmcblk0` and the eMMC `mmcblk2`; check, do not assume:

```bash
lsblk -o NAME,SIZE,TYPE,MODEL
cat /sys/block/mmcblk*/device/type    # SD or MMC; the MMC one is the eMMC
```

Make the eMMC read-only first, then read it:

```bash
emmc=/dev/mmcblk2                     # whatever the check above says
sudo blockdev --setro "${emmc}" "${emmc}boot0" "${emmc}boot1"
blockdev --getro "${emmc}" "${emmc}boot0" "${emmc}boot1"    # expect 1 1 1
sudo sfdisk --dump "${emmc}" > emmc-partition-table.txt
```

Copy it out, over SSH (the phone needs a network) or to a USB drive mounted at
`/mnt/usb`:

```bash
sudo dd if="${emmc}"       bs=1M status=progress | ssh user@computer 'cat > pinephone-emmc.img'
sudo dd if="${emmc}boot0"  bs=1M                 | ssh user@computer 'cat > pinephone-emmc-boot0.img'
sudo dd if="${emmc}boot1"  bs=1M                 | ssh user@computer 'cat > pinephone-emmc-boot1.img'
# or: sudo dd if="${emmc}" of=/mnt/usb/pinephone-emmc.img bs=1M conv=fsync status=progress
```

Verify by hashing both sides and comparing:

```bash
sudo sha256sum "${emmc}" "${emmc}boot0" "${emmc}boot1"     # on the phone
sha256sum pinephone-emmc*.img                              # on the computer
```

The sizes in bytes must match too (`blockdev --getsize64`). Keep the three
images and the partition table until the project no longer needs the way back.
Reading `boot0` and `boot1` is fine; nothing writes to them.

## Step 4: first boot of the test image, with serial capture

On the computer, start the capture **before** powering the phone, with the
serial cable plugged in and the UART switch set as the wiki says:

```bash
picocom -b 115200 --logfile pinephone-first-boot.log /dev/ttyUSB0
```

Insert the microSD card, power on, and let it run. If nothing prints within
about a minute, power off and take the card out: nothing was written to the
eMMC. Capture, from power-on:

- the SPL banner and U-Boot's banner (version, build date);
- the DRAM size U-Boot reports (2 GiB is expected);
- the board or model line, and which device tree it selected (this is the PL6
  decision: compare with Step 1);
- the distro-boot lines: the ESP binary found and run (`BOOTAA64.EFI`), and
  whether it looked at the eMMC after the card;
- the GRUB menu and the kernel command line;
- the kernel log to a login prompt, or to where it stops.

If it stops, interrupt autoboot at the U-Boot prompt (any key) and capture:

```
version
echo ${fdtfile}
mmc list
part list mmc 0
```

and, once logged in over serial: `uname -r`, `cat /proc/device-tree/model`,
`dmesg`, `lsblk`.

Afterwards: power off, remove the card, and say what happened. If the card was
the only thing the phone booted from, the eMMC is exactly as it was. Step 3's
hashes are how to prove that.

## Step 5: install to the eMMC (replaces Mobian)

Only after Step 3's backup is verified and Step 4 shows the card image boots
to a login. **Kepler says "go" in chat for this step**; nothing here is run
without it. The boot ROM tries the microSD slot first, so with the card in the
phone still boots from the card, and a bad eMMC install is undone by booting a
card and writing the Step 3 backup back.

First, read what Mobian uses from the **backup** (nothing touches the phone):

```bash
sfdisk -d pinephone-emmc.img
for sector in 16 256; do
  echo "sector ${sector}:"; dd if=pinephone-emmc.img bs=512 skip=${sector} count=1 status=none | xxd | head -2
done      # eGON.BT0 at byte 4 means a bootloader image starts at that sector
xxd -l 64 pinephone-emmc-boot0.img | head -4   # all zeros means boot0 holds nothing
```

This says where Mobian's U-Boot lives. If Mobian's bootloader is in `boot0`,
then writing the image to the eMMC proper leaves it there, and the boot ROM
may try it before looking at 128 KiB; that is a reason to stop and ask, not to
write `boot0` (nothing in this plan writes `boot0` or `boot1`).

Boot the card image, then on the phone write the image to the eMMC. The image
comes over SSH so no 8 GB copy has to fit on the card:

```bash
emmc=/dev/mmcblk2                      # as found in Step 3
sudo umount "${emmc}"p* 2>/dev/null; true
sudo blockdev --setrw "${emmc}"        # only this device, not boot0 or boot1
ssh user@computer 'cat pinephone.raw' | sudo dd of="${emmc}" bs=4M conv=fsync status=progress
sync
```

Check it, without reading anything from the phone you do not need to:

```bash
sudo ALLOW_BLOCK_DEVICE=1 write-firmware.sh --check "${emmc}" u-boot-sunxi-with-spl.bin   # copy both over first
sudo sfdisk --verify "${emmc}"
sudo cmp -n $((8*1024*1024*1024)) "${emmc}" <(ssh user@computer 'cat pinephone.raw')   # the whole 8 GiB image reads back
sudo blockdev --setro "${emmc}"
```

Then power off, **take the card out**, power on with serial attached (Step 4's
capture) and see whether the phone boots from the eMMC. The captured lines
that matter are the same as Step 4's, plus which device U-Boot booted from.

To undo: boot a card, `blockdev --setrw`, and write `pinephone-emmc.img` back
with `dd`, then check its hash against Step 3's. The Mobian partition table and
filesystems come back exactly; `boot0` and `boot1` were never changed.

## What this does not do

No Tow-Boot, no write to the eMMC's `boot0` or `boot1`, no change to the SPI
(the phone has none), and no write to the eMMC at all before Step 3's backup is
verified and Kepler has said go to Step 5. If any step asks for more than that,
stop and ask.

## Not verified (read this first)

- That the boot ROM tries 128 KiB on the PinePhone's microSD slot. This is the
  point of the test.
- Where the revision is printed, the position and numbering of the switches,
  and the headphone-jack wiring: from memory of the Pine64 wiki, which could not
  be read from here.
- The eMMC and microSD device names (`mmcblk2` and `mmcblk0`). Check on the
  device.
- Where Mobian's bootloader is (the eMMC's 8 KiB, 128 KiB, or `boot0`), and
  whether the boot ROM would pick it over 128 KiB on the eMMC. Step 5 reads it
  from the backup first.
- That the phone boots, or only charges, on USB power with a dead battery.
