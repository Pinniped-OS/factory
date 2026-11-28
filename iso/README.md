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
