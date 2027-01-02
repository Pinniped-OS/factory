# PinePhone: back up the eMMC from a microSD card (runbook)

For factory#251. Steps 1 to 4 were run on Kepler's PinePhone on 2026-12-07 and
08 (see "Seen on a PinePhone" below). Every step that boots code on the phone
needs Kepler's explicit OK in chat first.

The first boot is a card that backs up the eMMC by itself. It needs no serial
cable, passcode or network. It also answers whether the phone's boot ROM runs
Fedora's U-Boot from a microSD card at 128 KiB, which CI cannot test, and which
revision the board is. The eMMC (Mobian) is only read.

## What you need

| Item | Notes |
|---|---|
| A microSD card, 64 GB for a 32 GB eMMC | Everything on it is erased. It must have room for the system and for as many bytes as the eMMC holds, plus 1 GiB; a 32 GB card is too small for a 32 GB eMMC. |
| A computer with a card reader | About 2 GB of free space for the download, and room for the backup (6.4 GB for Kepler's phone). |
| The phone, charged or on its charger | |

A 3.3 V serial cable for the headphone jack is **not** needed for this, but is
the only way to find out why if the card never reaches Linux.

## Step 1: write the card (on the computer)

Run Step 1 and Step 3 in a shell on the computer itself, not inside a distrobox
or toolbox: a container does not have the real root access the card needs. From
a distrobox shell, `host-spawn bash` opens one (`exit` leaves it).

The `pinephone` workflow's `backup-card` job publishes the image it tested as
the artifact `pinephone-backup-card` (kept 14 days; it holds nothing private):

```bash
gh run download RUN-ID --repo Pinniped-OS/factory --name pinephone-backup-card --dir ~/pinephone-card
cd ~/pinephone-card
sha256sum -c SHA256SUMS
```

Find the card and check it is the card, by size and model:

```bash
lsblk -o NAME,SIZE,TRAN,RM,MODEL,LABEL,MOUNTPOINTS
```

Then write it. Replace `/dev/sdX` with the whole card (no partition number) in
all three commands, after unmounting anything the desktop mounted from it:

```bash
sudo wipefs --all /dev/sdX
zstd -dc pinephone-backup-card.raw.zst | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress
zstd -dc pinephone-backup-card.raw.zst | sudo cmp -n 8589934592 - /dev/sdX && echo "card matches"
```

If the last command reports a difference, check whether the desktop mounted the
card in between (mounting changes it): unmount it and write it again.

## Step 2: back up the eMMC (Kepler's OK first)

1. Power the phone off completely.
2. Put the card in the phone's microSD slot and power on. No buttons to hold.
3. Leave it on the charger and **do not press the power button** until the light
   is green or red. On a PinePhone 1.2 with a 32 GB eMMC the run took 33 minutes.

What you may see:

- **Status light blue:** working. **Green:** done and checked. **Red:** failed or
  stopped; the reason is on the card.
- **Mobian's lock screen:** the phone booted from the eMMC, so the card did not
  boot. That is a result too: power off and say so.

When it is green or red, hold the power button until the phone is off, and take
the card out. The light is not the proof: `STATUS` in Step 3 is.

A card written from CI run 47947893254 or earlier powers off on a short press of
the button, and shows **green even though it was stopped**. It can still be used:
a card without a good backup starts again on its next boot.

## Step 3: read the result (on the computer)

Put the card back in the reader. Its second partition (label `root`) holds the
results, readable by root only:

```bash
sudo sh -c 'cat /run/media/$SUDO_USER/root/ostree/deploy/default/var/pinephone-backup/STATUS'
mkdir -p ~/pinephone-results
sudo sh -c 'cd /run/media/$SUDO_USER/root/ostree/deploy/default/var/pinephone-backup && cp STATUS *.txt SHA256SUMS *.img.zst /home/$SUDO_USER/pinephone-results/ && chown -R $SUDO_USER: /home/$SUDO_USER/pinephone-results'
```

| File | What it says |
|---|---|
| `STATUS` | `OK` and a time, or `FAILED:` and why |
| `system.txt` | the device tree model (the revision U-Boot picked), kernel, disks |
| `SHA256SUMS`, `sizes.txt` | the eMMC, `boot0` and `boot1` as read |
| `emmc-partition-table.txt`, `emmc-bootloader-offsets.txt` | Mobian's layout and where its bootloader sits (`eGON.BT0` at sector 16 or 256) |
| `log.txt`, `dmesg.txt`, `journal.txt` | what happened |

The backup itself is `emmc.img.zst`, `emmc-boot0.img.zst` and
`emmc-boot1.img.zst`, copied to `~/pinephone-results` by the command above. It
holds everything on the phone, so keep it private. It was checked against the
eMMC on the phone; check the copy on the computer:

```bash
cd ~/pinephone-results && while read -r want name; do got=$(zstd -dc "$name.zst" | sha256sum | cut -d' ' -f1); [ "$got" = "$want" ] && echo "$name OK" || echo "$name DIFFERS"; done < SHA256SUMS
```

**Do not write anything else to the card until `STATUS` says `OK` and every
line of that check says `OK`.** Until then the card may hold the only copy.

A card that already holds a good backup never overwrites it, so booting it again
is harmless.

## Step 4: try Phosh from the card

Only after Step 3's check passed, or on a different card (16 GB or larger):
writing this image erases the backup on the card.

It is Hooded, logged straight in as `pinniped` with no password. It does not
touch the eMMC, so Mobian is still there when the card is out. Download the
`pinephone-phosh-card` artifact and write it as in Step 1, with these names:

```bash
gh run download RUN-ID --repo Pinniped-OS/factory --name pinephone-phosh-card --dir ~/pinephone-phosh
cd ~/pinephone-phosh
sha256sum -c SHA256SUMS
lsblk -o NAME,SIZE,TRAN,RM,MODEL,LABEL,MOUNTPOINTS   # find the card; unmount its partitions
sudo wipefs --all /dev/sdX
zstd -dc pinephone-phosh-card.raw.zst | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress
zstd -dc pinephone-phosh-card.raw.zst | sudo cmp -n 12884901888 - /dev/sdX && echo "card matches"
```

Then, with Kepler's OK, boot the phone with it. The first boot is slow. Note
what appears on the screen, and whether touch and Wi-Fi work. Afterwards
`ostree/deploy/default/var/log/pinephone-phosh.txt` on the card's `root`
partition records the drivers and renderer.

## Reaching the phone over USB

The Phosh cards make the USB-C port a gadget: plug the phone into a computer and
it presents an Ethernet adapter (`usb0` on the phone) and a serial console. The
phone's NetworkManager shares `172.16.42.1/24` on it, so the computer gets an
address by DHCP, and SSH listens on `172.16.42.1` only:

```bash
ssh -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no pinniped@172.16.42.1
```

The password is empty (press Return). A serial console is on the computer as
`/dev/ttyACM0`, for when networking fails (`sudo screen /dev/ttyACM0 115200`;
log in as `pinniped`). The options let you skip the host-key question: a new
card makes new keys. This is for test cards: anyone who can plug in a cable can
log in.

**It works once the OTG port's host controllers are out of the way (tested
2026-12-13, one PinePhone).** The cause was not the ANX7688 chip. The device tree
enables `ehci0` and `ohci0` (`usb@1c1a000`, `usb@1c1a400`), which share the OTG
port's PHY with the gadget controller. When their drivers load, the kernel logs
`phy ... Changing dr_mode to 1` (host): the PHY then reports `USB` and
`USB-HOST` together, forces the ID line low, and the controller waits for power as
a host (`mode` `a_wait_vrise`, UDC `not attached`, DevCtl `0x19`). With
`modprobe.blacklist=ehci_platform,ohci_platform` on the kernel command line the
gadget reached `configured`, mode `b_peripheral`, `USB-HOST=0`, and the computer
saw `Pinniped OS` (`1d6b:0104`) with an Ethernet adapter and `ttyACM0`. Booting
a device tree with only `usb@1c1a000` and `usb@1c1a400` set to `disabled`
(through `kexec`) gave the same result with no blacklist, and the second pair
(`usb@1c1b000`, `usb@1c1b400`, which I believe is the modem's) loaded normally.
So the fix is those two device-tree nodes, which belongs in the kernel package;
the blacklist also removes the second pair and is only for test cards.

Two more things were needed on the phone's side. NetworkManager's own udev rule
(`85-nm-unmanaged.rules`) marks every gadget interface unmanaged, so `usb0` never
got an address until `86-pinephone-usb.rules` set `NM_UNMANAGED=0` for it. And
unbinding the USB controller (`musb-sunxi`) or the PHY oopses the kernel in
`devm_usb_phy_release` (7.3.0): do not do it.

Earlier wrong turns, kept so nobody repeats them: the controller's register dump is
at `/sys/kernel/debug/usb/musb-hdrc.2.auto/regdump`, and the computer's port did
power the phone throughout (battery draw fell from 557 mA to 84 mA).

The USB-C port also supports DisplayPort output but, as far as the Pine64 wiki
says, no JTAG. The other way in without moving the card is the headphone jack's
UART (DIP switch 6 off, 3.3 V, 115200 8N1, tip RX, ring TX, sleeve GND; the phone
is DTE), which needs a serial adapter cable.

## Dump and experiments after boot (`pinephone-shotgun`)

Both Phosh cards run `pinephone-shotgun` 90 seconds after every boot. It needs no
typing on the phone. **Plug the USB cable in before powering on**: the USB
experiments wait up to three minutes for power on the port.

1. **Dump** (read-only): kernel, journal, the device tree the kernel was given
   (diffed against the card's DTB files), clocks, regulators, GPIO owners, pin
   muxing, the AXP803's registers, power supplies, extcon, USB and SDIO state,
   the musb registers, the USB PHY control register through `/dev/mem`, radios,
   audio and sensors. Probes that fail say so and the run goes on.
2. **USB experiments**, stopping at the first one that leaves the gadget
   attached (it then stays up): `soft_connect` off and on, unbind and rebind the
   gadget, write `peripheral`/`otg`/`host` to the controller's `mode`, rebind the
   USB controller, rebind its PHY too, reload its modules. The gadget is
   restored afterwards. Dynamic debug is on for the USB, PHY, extcon, MMC core
   and sunxi-mmc code, so the dmesg of each step names the failing command.
3. **Wi-Fi experiments**: rebind only the Wi-Fi SDIO host `1c10000.mmc`, plain,
   then with the Bluetooth enable line PL4 held high, then low. A found SDIO
   device ends the phase. The script names devices by address and refuses to
   unbind anything but the Wi-Fi host, the USB controller and its PHY: never the
   card (`1c0f000.mmc`) or the eMMC (`1c11000.mmc`); `test-shotgun.sh` checks that.
4. **Dump again**, then `SUMMARY.txt`.

Where: `var/log/pinephone-shotgun/boot-NNN/` under `ostree/deploy/default/` on
the card's second partition (the last five boots are kept). Read `SUMMARY.txt`
first (one line per experiment, the USB samples, and the last step started, which
is where a hang happened), then `shotgun.log`, `dump/`, and each step's
`dump/usb-*.dmesg` or `dump/wifi-*.dmesg`.

To run something else without rebuilding the card, copy a script to
`ostree/deploy/default/var/lib/pinephone-shotgun/override.sh` on the card's root
partition. It runs instead, as root, on the next boot, and can start with
`SHOTGUN_SOURCE_ONLY=1 . /usr/libexec/pinephone-shotgun` to use `grab`, `step`,
`result`, `usb_sample` and the rest. `touch .../var/lib/pinephone-shotgun/disable`
switches the service off. This is test-card behaviour: it runs whatever is on the
card as root.

Not included: booting variants of the device tree with `kexec` (a Wi-Fi reset
delay, a 32 kHz clock, `dr_mode = otg`). That boots something new on the phone
and needs its own go.

## Later: install to the eMMC (not ready)

Kepler wants Pinniped OS on the eMMC in place of Mobian. It is **not** ready to
do, and nothing above does it.

The backup shows the phone already has **Tow-Boot** (2021.10-005, `mmcboot`
variant) in `boot0`. According to the boot script stored there, holding
**Volume Up** while it starts presents the eMMC to a computer over USB as a
disk, and holding **Volume Down** boots the microSD card. Neither has been
tried. The boot ROM tries the microSD card before the eMMC, so take the card out
to reach Tow-Boot.

It needs:

- a second copy of the verified backup, somewhere other than this computer;
- a decision to keep Tow-Boot and write only the eMMC's main area, and a check
  that Tow-Boot 2021.10 can boot the Pinniped image from it;
- a way to log in. The card images built so far have neither a password nor an
  SSH key;
- a tested way back (write `emmc.img` to the eMMC again, over Tow-Boot's USB disk
  or from a card);
- Kepler's "go" in chat. `boot0` and `boot1` are not written.

## Seen on a PinePhone (2026-12-07)

- PinePhone **1.2 with 3 GB of memory and a 32 GB eMMC**.
- Fedora's U-Boot 2026.10 booted from the card, so the boot ROM loads the SPL
  from 128 KiB; then GRUB and Fedora's 7.3.6 kernel with the 1.2 device tree.
- The status light works, and the card's root partition grew.
- A complete backup: `STATUS` said `OK`, and the eMMC, `boot0` and `boot1`
  images copied to the computer match their hashes and sizes. It was made with
  the card from CI run 47947893254 plus a `logind` setting ignoring the power
  button; the phone logged two short presses during that run, and it carried on.
  Two earlier runs without the setting were cut short by a press.
- Tow-Boot is in `boot0`; sectors 16 and 256 of the main area are empty.
- The phone's clock was unset (1970 in the real-time clock), so the date in
  `STATUS` is not the real one.
- The Phosh card boots to Phosh, drawn by `lima` on the Mali-400, and touch
  works.
- Wi-Fi does not: `wifi-pwrseq: error -ENOENT: reset control not ready`. From the
  v7.3 source, `drivers/reset/core.c` rejects the radio's 3-cell `reset-gpios`;
  Linux master falls back to plain GPIOs there.
- With that fix (a 7.3.0 kernel with commit 586a87701101, from the packages
  repository's `linux-sun50i-a64`) the power sequencer loads, but the radio's
  SDIO port still logs `mmc2: Failed to initialize a non-removable card`: the
  chip never answers, so there is no `wlan0` (2026-12-13). In the device tree its
  only control is a reset on PL2, its supply is a fixed always-on regulator, and
  there is no post-reset delay or 32 kHz clock; mainline's Pinebook (the same
  chip) has the same reset and no clock either. Causes not told apart: a delay, a
  clock, the reset's polarity or order against Bluetooth's enable (PL4), the 1.8 V
  rail, or the hardware. The battery was healthy (69%, 3.86 V under load).
- No Bluetooth adapter and no modem appeared.
- Wi-Fi, Bluetooth and the modem were chased further over USB SSH (2026-12-13):
  - A device tree with `post-power-on-delay-ms = <400>` and
    `clocks = <&rtc 1>` (`ext_clock`) on the power sequencer, loaded with `kexec`,
    changed nothing: the init attempt took 1.6 s instead of 77 ms and still found
    no chip. DIP switch 2 in both positions, and all six switches flipped, gave the
    same.
  - Bluetooth's serial device binds `hci_uart_h5`, the enable line (PL4) is high,
    and no `hci0` appears or error is logged.
  - **The modem works.** Its battery supply is switched by PL7 (`4G-PWR-BAT`,
    line 7 on the `1f02c00.pinctrl` GPIO chip, high = on); the kernel and the device
    tree never set it, so something has to (eg25-manager does not appear to).
    With PL7 high, then eg25-manager's sequence (PC4 reset and PB3 power key high
    for 200 ms, reset low, power key low after 1 s; lines 68 and 35 on
    `1c20800.pinctrl`), the modem answered `AT` with `OK` on the UART
    (`/dev/ttyS2`, 115200) 7 s later: Quectel EG25, `EG25GGBR07A08M2G`,
    `AT+QGMR` `EG25GGBR07A08M2G_01.001.01.001`. My two earlier modem tests never set
    PL7, so they proved nothing.
  - The DIP switches: "on" is toward the top of the phone (switch 1 modem, 2
    Wi-Fi/Bluetooth, 3 mic, 4 rear camera, 5 front camera, 6 headphone/UART), and
    Pine64 says to move them with the phone off. My tests with the switches down
    were invalid, and I moved them with the phone running.
  - **The modem also works over USB** once `ehci0`/`ohci0` are disabled in the device
    tree and nothing is blacklisted: it stays powered through a `kexec`, enumerates
    as `2c7c:0125` Quectel EG25-G on `1c1b000.usb` with `cdc-wdm0` (`qmi_wwan`,
    interface `wwu1i4`) and `ttyUSB0`-`ttyUSB3`, and ModemManager lists it.
  - v1.2b schematic, page 14 (Wi-Fi/BT, RTL8723CS), read directly: `CHIP_EN` is
    DCDC1 (3.3 V) through DIP pole SW1-B and a 10 k / 10 k divider, not a GPIO;
    PL2 (`WL-PMU-EN`) and PL4 (`BT-RST-N`) go to chip pins `GPIO[9]` and `GPIO[11]`
    with 100 k pull-ups to `VCC-PG`; the chip has its own 24 MHz crystal and no
    32 kHz input (the clock tries were pointless); `VBAT` is the battery
    directly ("MODEM/WIFI" on the power tree). Page 6 says "The IO voltage of WIFI
    and BT modules is 3.3v" and the power tree has `DLDO4 3.3V WIFI-IO`, but the
    kernel's device tree sets `vcc-wifi-io` to exactly 1.8 V. A device tree with
    that rail at 3.3 V (chip IO-select `VDIO_33` is tied to 3.3 V) still found no
    chip: `mmc2: Failed to initialize a non-removable card`; the same with a 400 ms
    post-reset delay added also found none.
  - **Volume keys: kernel gap, nothing in the image.** The live device tree has
    `Volume Up` (KEY_VOLUMEUP, 0x30d40 uV) and `Volume Down` (KEY_VOLUMEDOWN,
    0x61a80 uV) on `lradc@1c21800` with the right compatible, but the kernel ships
    no `sun4i_lradc_keys` driver (`CONFIG_KEYBOARD_SUN4I_LRADC` is not built; it is
    already in the #249 audit). Passed to the kernel package owner.
  - Wi-Fi and Bluetooth stay silent with the switches up; the Wi-Fi power
    sequencer (PL2) matches the 1.2 device tree in the kernel source. Cause open.

## Not verified (read this first)

- Wi-Fi and Bluetooth. Both failed on this phone in every valid state tried
  (the modem needs PL7 high and answers AT over its UART); whether the board or
  the software is at fault is not known. USB
  data is fixed (see above), tested on this one phone only.
- Audio, suspend, charging and the cameras.
- Tow-Boot's USB disk and microSD buttons.
- Writing the backup back to the eMMC.
- Whether the phone boots on charger power with a flat battery.
