# Hardware boot tests

How a boot test on a real device is described, checked and recorded
(factory#255). This is the contract only. No device is wired up, nothing
here runs on hardware in CI, and no write to a device is automated. Every
flash stays behind Kepler's explicit OK.

The same contract fits a person following the manual checklist (#42), a
QEMU run, and a future lab harness. Each of them produces the same record.

Everything lives in `tests/hardware`:

| File | What it is |
| --- | --- |
| `schema.yaml` | Schema for one device catalogue entry |
| `devices/` | Placeholder example entries, never real units |
| `catalogue.py` | Loads and checks a catalogue directory |
| `result-schema.yaml` | Schema for one result record |
| `ledger.py` | Validates and appends records to the results ledger |
| `nonce.py` | Makes nonces and checks console captures for the nonce line |
| `partitions.py` | The forbidden partition list, shared by everything below |
| `flash.py` | The `fastboot` and `qdl` wrapper |
| `flash_lint.py` | The lint for flash commands in this repo's scripts |
| `schemalite.py` | A small JSON Schema checker, so nothing needs PyYAML |

Run the tests with:

```sh
python3 -m unittest discover -s tests/hardware -p 'test_*.py'
```

## File format

The issue asks for YAML. Python's standard library has no YAML parser and
the project avoids new dependencies, so the `.yaml` files here are written
in YAML's JSON subset: double-quoted keys and strings, no comments. Any
YAML tool reads them, and so does Python's `json` module. Use a `notes`
field where you would have written a comment.

The schemas use a small part of JSON Schema (draft 2020-12): `type`,
`properties`, `required`, `additionalProperties`, `items`, `minItems`,
`uniqueItems`, `enum`, `const`, `pattern`, `minLength` and `$ref` into
`$defs`. `schemalite.py` checks exactly those and stops with an error on
any other keyword, so a schema can't rely on a check that never runs.

## Device catalogue

One file per unit, named `<id>.yaml`. The repo is public, so real units
live in a private directory that you pass with `--catalogue`. Only the
placeholder examples (`example-sdm845-phone`, `example-sd-board`) are in
the repo. Never put a serial number, IMEI, address or account name in an
entry.

| Field | Meaning |
| --- | --- |
| `id` | Short name, also the file name. `example-` ids are examples. |
| `description` | What the unit is. |
| `substrate` | `hardware` for a physical unit, `qemu-virt` for QEMU's generic machine, `qemu-soc` for a QEMU model of the device's own SoC or board. |
| `example` | True for placeholders. Must match the `example-` prefix. |
| `hold`, `hold_reason` | True stops `flash.py` and any harness from starting a run on the unit. A run already made can still be recorded. Examples are always held. |
| `boot_chain` | Each stage in order, e.g. `pbl`, `xbl`, `abl`, `lk2nd`, `linux`. |
| `power.method` | `manual`, `usb-relay`, `smart-plug`, `button-box`, `battery-pull` or `none`. |
| `recovery.mode`, `recovery.entry` | The recovery path and how to reach it by hand. |
| `console.kind` | `uart`, `usb-serial-gadget`, `ssh`, `display-only` or `none`. |
| `console.nonce_channels` | Where a test can read the nonce line: `serial`, `kmsg`, `tty1`. |
| `flash.tool` | `fastboot`, `qdl` or `none`. |
| `flash.allowed_partitions` | The only partitions `flash.py` writes. Exact names; `boot` also covers `boot_a` and `boot_b`. |
| `forbidden_partitions` | Names (globs allowed) added to the global forbidden list. |
| `backups_verified` | `verified`, `date` and `notes`. A backup counts once it was read back. |
| `account_locks` | `checked` and `locks` (`frp`, `activation-lock`, `carrier`, `mdm`, `other`). |

`catalogue.py check DIR` also checks what the schema can't: the id matches
the file name, no allowed partition is on any forbidden list, examples are
held, a verified backup has a date.

## Detection levels

A run says how far the boot got. Each level builds on the ones below it.

| Level | Meaning | Typical evidence |
| --- | --- | --- |
| L0 | Firmware alive | USB enumerates (fastboot, EDL), a boot ROM banner, a screen lights |
| L1 | Bootloader hand-off | The last bootloader prints that it starts the kernel |
| L2 | Kernel | The kernel banner and command line on the console |
| L3 | Userspace | systemd reaches a target; a login prompt |
| L4 | This deployment | The nonce line matches, and `bootc status` shows the image digest under test as booted |
| L5 | Session and peripherals | A bootrr-style check of drivers and devices, and the session starts |
| L6 | Updates | `bootc upgrade`, reboot, `bootc rollback`, reboot, each checked like L4 |

Each level is `pass`, `fail` or `skip` (not observed or not attempted).
Nothing may pass above a failure. L5 and L6 can only pass if L4 did,
since without the nonce nothing proves which deployment they ran on.

## The nonce line

A per-run nonce proves the boot that was watched is the one this run
started, on the deployment under test, not the previous one or an old log.
This section is the specification. No image prints the line yet.

**Making the nonce.** The test host makes a fresh 128-bit random nonce for
each run (`nonce.generate()`, 32 lower-case hex digits). It is never baked
into an image, or the previous deployment could print it too.

**Handing it over.** Where the test can set the kernel command line (QEMU
`-append`, `fastboot boot` with `--cmdline`, a U-Boot or GRUB entry it
controls), it adds `pinniped.nonce=<nonce>`. Where it can't, the image
uses the kernel's boot id (`/proc/sys/kernel/random/boot_id` without the
dashes) instead, a random UUID that is new on each boot.

**The line.** Once `bootc status` can answer, the image prints one line of
at most 79 characters, so it fits a single row of an 80-column console:

```text
PINNIPED-NONCE1 n=<32 hex> s=<cmdline|boot> i=<first 16 hex of the booted image digest>
```

`s=cmdline` means the nonce came from `pinniped.nonce=`; `s=boot` means it
is the boot id. `i=` is taken from `bootc status`, the booted image's
digest.

**Where.** The same line goes to:

- **kmsg**: written to `/dev/kmsg`, so it shows in `dmesg` and the
  journal, and on every kernel console.
- **serial**: every serial console named by `console=` on the kernel
  command line, written directly, so it shows even with a quiet kernel
  log level.
- **tty1**: written directly to `/dev/tty1`, without a kernel timestamp,
  so a person or a camera can read it.

The image prints it again every 30 seconds until a user logs in, so a
console attached late still sees it.

**Checking it.** `nonce.check()` takes the text captured from each
channel for one boot and:

1. finds the line on each channel (kernel prefixes and timestamps are
   fine);
2. refuses a channel with two different lines, since the capture spans
   more than one boot;
3. checks `i=` against the digest under test;
4. with a command-line nonce, checks `n=` is the nonce this run made and
   `s=cmdline`; with a boot id, checks the nonce is not already in the
   ledger;
5. checks every channel agrees, and that every channel the test requires
   (from `console.nonce_channels`) showed the line.

L4 passes when that check passes and `bootc status --format=json`, read
over the serial console or ssh, shows the full digest under test as
booted. The channels that passed go in the record's `nonce_seen_on`.

## Results ledger

A ledger is a directory with one JSON Lines file per image digest,
`sha256-<hex>.jsonl`. Each line is one run. Where the ledger lives is not
decided yet; nothing is recorded in this repo.

A record (`result-schema.yaml`):

| Field | Meaning |
| --- | --- |
| `schema` | `pinniped-hw-result/1` |
| `image_digest` | `sha256:<64 hex>`, the image under test and the ledger key |
| `image_ref` | Optional, e.g. `ghcr.io/pinniped-os/monk:45` |
| `device_id` | A catalogue id for `manual` and `lab` runs, or a machine name like `qemu-x86_64` |
| `substrate` | `hardware`, `qemu-virt` or `qemu-soc`; must match the catalogue entry when there is one |
| `runner` | `manual` (#42), `qemu`, `emulator` or `lab` |
| `nonce`, `nonce_seen_on` | This run's nonce and the channels where it was confirmed |
| `started_at`, `finished_at` | UTC, `YYYY-MM-DDTHH:MM:SSZ` |
| `target_level`, `levels` | The level the run aimed for, and `pass`, `fail` or `skip` for L0 to L6 |
| `result` | `pass`, `fail`, or `error` when the harness broke |
| `evidence`, `notes` | Optional: where logs and photos are, and anything else |
| `prev` | Set by `ledger.py`: the sha256 of the previous line in the file |

`ledger.py append DIR RECORD.json` validates the record, checks the whole
ledger first, refuses a nonce that was used before, and appends one line
in canonical form. For `manual` and `lab` runs it needs `--catalogue` and
checks the device id. It never rewrites a line. Because each line carries
the hash of the one before it, `ledger.py verify DIR` notices a line that
was edited, removed or reordered by anything else, and `append` refuses to
add to a ledger that fails it.

### Emulator runs and the hardware gate

Emulator runs write the same records with the same nonce line, so the
format gets exercised without a device. They never stand in for hardware:

- a `qemu` or `emulator` run can't claim `substrate: hardware`, and a
  `lab` run must be `hardware`;
- `ledger.counts_for_hardware_gate()` is true only for a passing `manual`
  or `lab` run with `substrate: hardware`, and `ledger.hardware_passes()`
  returns only those records for a digest. A future publish gate for a
  hardware tag must use them, so a green emulator run never publishes one.

Emulator jobs hold no registry or signing credentials. QEMU's TCG mode is
not a security boundary, so code inside the guest must be assumed able to
reach anything the job can.

Emulated flashers (fastboot over TCP, a Qualcomm EDL Sahara and Firehose
mock) are possible future work, not part of this contract.

## Flash wrapper

`flash.py` stands in front of `fastboot` and `qdl`:

```sh
tests/hardware/flash.py --catalogue ~/pinniped-units --device my-phone -- \
    fastboot flash boot_a boot.img
```

By default it only prints the partitions the command writes and the
command itself, and runs nothing. It refuses, even in a dry run:

- any write to `xbl*`, `abl`, `tz`, `persist`, `modemst*`, `fsg` or
  `fsc`, with or without a slot suffix, or to anything on the device's own
  forbidden list;
- any write to the partition table or a whole LUN (`partition:N`, `gpt*`,
  `PrimaryGPT`, `BackupGPT`, `lun*`);
- any partition that is not on the device's allowlist, including the
  `userdata`, `cache` and `metadata` that `-w` erases;
- `fastboot flashing`, `oem`, `flashall`, `update`, `--set-active` and any
  command or option it doesn't know;
- for `qdl`, any XML with `patch` entries (they rewrite the GPT), a
  `program` or `erase` entry with no label or at sector 0, or provisioning
  entries.

With `--execute` it also needs the unit not to be an example or on hold.
For a write it needs verified backups and checked, cleared account locks.
Then a person at a terminal has to type the device id. It does not run
from a script or CI.

## Flash script lint

`flash_lint.py` reads every tracked shell script (`*.sh`, `*.bash`, a
`sh` or `bash` shebang), Justfile and workflow, and flags:

- `fastboot flash`, `erase` or `format` of a forbidden partition, the
  partition table or a whole LUN, and any `fastboot flashing`, `oem`,
  `flashall` or `update`;
- `qdl` with an XML file that writes such a partition;
- `dd of=` or `bmaptool copy` onto a whole disk or a numbered partition;
- any of these where the partition or target is a shell variable.

Writing a whole SD card with `dd` or `bmaptool` is the normal way to
install a Pi image, so it is flagged but can be accepted with a reason on
the same line: `# hw-lint: allow the user picks the card`. A forbidden
partition, a partition table write or an unlock can't be accepted that
way. Markdown, Python scripts and `tests/hardware` itself are not scanned.

On 2026-12-06 it scanned 86 files and flagged nothing: no script in the
repo writes to a device yet.

## CI

`.github/workflows/hardware-contract.yml` runs the unit tests, checks the
example catalogue and runs the lint. It runs on pull requests and pushes
to `main` that touch `tests/hardware`, workflows, `*.sh`, `*.bash`,
Justfiles, or anything under a `bin` or `libexec` directory, and on every
merge queue batch. A shebang script elsewhere with no extension is still
linted, but only when one of those paths also changes. It is not a required check. Merge order still
waits for it, like any other check on a pull request.

## Not in this contract yet

- Making the QEMU boot gate (#29, #183) write these records.
- Holding back a publish until a hardware result exists (the #75 rule),
  and nightly regression runs.
- Choosing labgrid or CI-tron, buying a power or button box, and wiring
  any real device. Those are Kepler's decisions.
- An image unit that prints the nonce line. Only the format is set here.
