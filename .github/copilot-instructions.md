# Copilot instructions for the Pinniped OS factory

The factory builds the Pinniped OS bootc images (Monk, Harbor, Ribbon, Ringed,
Hooded, Harp, Elephant, Leopard and their platform overlays) and publishes them to
`ghcr.io/pinniped-os`. Read `README.md`, `docs/tags.md` and `docs/variants.md`
before changing what an image contains or how it is tagged.

## Where things live

- `images.toml` is the source of truth for the build matrix. CI reads it
  through `.github/scripts/matrix.py`; never hardcode an image list in a
  workflow.
- `Containerfile` plus `build_files/` build the images: `shared/` for every
  image, one folder per variant, `platforms/<name>/` for overlays such as
  `droidc`, `sdm845`, `rpi` and `surface`. `build_files/checks.sh` and each variant's
  checks script fail the build when an image is wrong.
- `system_files/` is copied into the image as is.
- `tests/` holds shell tests that run in CI; `.github/scripts/` holds the
  Python helpers and their `unittest` tests.
- `docs/` explains the tag scheme, the merge queue, droidc and each device.

## Build and test

- Build one image locally: `just build <image> [release] [platform]`, for
  example `just build monk 45 droidc`. `just lint <image>` runs
  `bootc container lint`.
- Python helpers: `python3 -m unittest discover -s .github/scripts -p 'test_*.py' -v`.
- Workflow pins: `python3 .github/scripts/check_workflow_pins.py`.
- Lint runs actionlint, zizmor and shellcheck (`.github/workflows/lint.yml`).
  Keep new workflows and scripts clean under all three.
- Every new test or check must run in CI. Wire it into
  `.github/workflows/build.yml` (or the relevant workflow); a script that
  nothing runs doesn't count.

## Rules

- Pull request titles follow Conventional Commits (`feat:`, `fix:`, `ci:`,
  `docs:`, `chore:`, with a scope where it helps, such as `fix(hooded):`).
- Link the issue in the body: `Fixes #N` when the pull request finishes the
  issue, `Part of #N` when it does one slice of it.
- Pin every third-party action to a full commit SHA with the version in a
  trailing comment, like the existing workflows. Verify the SHA matches the
  tag.
- Give each workflow `permissions: {}` at the top and grant the least each
  job needs. Never expose secrets to `pull_request` runs.
- Don't change signing keys, secrets, repository settings or the
  `release` environment. Don't publish, retag or delete published images in
  a pull request's own CI.
- Homebrew, Flathub and the developer tools belong in the shared base so every
  variant gets them. Don't preinstall Claude, `claude-tester` or other AI
  tools in any image.
- Follow Linux standards (XDG Base Directory, FHS, LSB): defaults under
  `/usr`, admin overrides in `/etc`, user state under XDG paths.
- Changes to a variant must not break the others: the matrix builds every
  image on every pull request.
- Keep changes small and focused on the linked issue. If the issue is bigger
  than one pull request, do the first slice and say what's left.
- Ask in the pull request rather than guess when an issue's requirement is
  unclear.
