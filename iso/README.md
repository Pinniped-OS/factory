# Install media

`.github/workflows/iso.yml` turns a published image into an Anaconda
installer ISO with [bootc-image-builder](https://github.com/osbuild/bootc-image-builder).

Run it from the Actions tab (**Build ISO**, then **Run workflow**), pick the
image and the architecture, and download the ISO from the run's artifacts.

The installer is interactive: Anaconda asks for the disk, a user and a
password, then installs the image. After install the machine tracks the same
tag, so `bootc upgrade` keeps it current.

`config.toml` holds bootc-image-builder's customizations. It is empty for
now; a first-boot setup is still open in factory#13.

## Rolling release

A run of **Build ISO** on `main` (not a pull request) also replaces that
image's ISO on the rolling `latest` prerelease: the ISO, its `.sha256` and a
cosign signature (`.sig`, `.bundle`) made with the image key in
`keys/cosign.pub`. Verify a download with:

    sha256sum -c pinniped-<image>-<release>-<arch>.iso.sha256
    cosign verify-blob --key cosign.pub \
      --bundle pinniped-<image>-<release>-<arch>.iso.sha256.bundle \
      pinniped-<image>-<release>-<arch>.iso.sha256

GitHub caps a release asset at 2 GiB; a larger ISO fails the publish job
rather than uploading a partial file. Today the run is started by hand; once
promotion to stable lands (factory#31) that step should start it per image.
