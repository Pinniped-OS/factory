# PinePhone: back up the eMMC from a microSD card (runbook)

For factory#251. **Nothing in this file has been run on the phone.** Every step
that boots code on the phone needs Kepler's explicit OK in chat first.

The first boot is a card that backs up the eMMC by itself. It needs no serial
cable, passcode or network. It also answers whether the phone's boot ROM runs
Fedora's U-Boot from a microSD card at 128 KiB, which CI cannot test, and which
revision the board is. The eMMC (Mobian) is only read.

## What you need

| Item | Notes |
|---|---|
| A microSD card, 16 GB or larger | Everything on it is erased. It must hold the 8 GiB image and then a copy of the 16 GB eMMC; a 32 GB or 64 GB card is comfortable. |
| A computer with a card reader | About 2 GB of free space for the download. |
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
   is green or red. Allow an hour: on a PinePhone 1.2 the first of three passes
   over its 32 GB eMMC took 10 minutes; the whole run has not been timed.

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

## Later: install to the eMMC (not ready)

Kepler wants Pinniped OS on the eMMC in place of Mobian. It is **not** ready to
do, and nothing above does it. It needs:

- a verified backup from Step 3, copied off the card;
- the bootloader offsets from Step 3: if Mobian's bootloader is in `boot0`, the
  boot ROM may keep using it, and that needs a decision before anything is
  written;
- an installer card, or a way to log in to the card image. The images built so
  far have neither a password nor an SSH key. The backup card cannot be reused:
  it keeps every eMMC read-only;
- a tested way back (write the backup to the eMMC from a card);
- Kepler's "go" in chat. `boot0` and `boot1` are not written.

## Seen on a PinePhone so far (2026-12-07)

From the card's logs, one run that a power button press cut short:

- PinePhone **1.2 with 3 GB of memory and a 32 GB eMMC**.
- Fedora's U-Boot 2026.10 booted from the card, so the boot ROM loads the SPL
  from 128 KiB; then GRUB and Fedora's 7.3.6 kernel with the 1.2 device tree.
- The eMMC and its `boot0` and `boot1` were found and kept read-only, the card's
  root partition grew, and the status light works.
- Sectors 16 and 256 of the eMMC are empty, so Mobian's bootloader is elsewhere,
  probably in `boot0` (not read yet).

## Not verified (read this first)

- A complete backup on the phone: copying and checking have only run on QEMU,
  with a stand-in disk.
- How long a whole run takes.
- Whether the phone boots on charger power with a flat battery.
