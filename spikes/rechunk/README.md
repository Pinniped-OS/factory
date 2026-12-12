# OCI handoff benchmark

This experiment compares the Fedora bootc image path through a BuildKit OCI tar archive with a direct OCI layout. It uses the current chunkah script for both paths, including Docker validation and push by digest to a registry on loopback. The regular image workflow continues to use the archive handoff.

## Run

Push the disposable `ci/matrix-rechunk-ab` branch to run Monk and Ringed on native amd64 and arm64 GitHub-hosted runners. GitHub requires a workflow with the `workflow_dispatch` trigger to exist on the default branch before it can be dispatched by hand. [GitHub Actions workflow events](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#workflow_dispatch)

On a disposable Linux runner with a recent Docker Buildx, Docker, rootful Podman, Skopeo, Python and jq, run these from the checkout after logging in to the Fedora base mirror if it requires authentication.

```bash
bash spikes/rechunk/benchmark.sh monk
bash spikes/rechunk/benchmark.sh ringed
```

The script uses a fresh BuildKit builder, port 5000 on loopback, and the same fixed container store names as the current rechunk script. Run one comparison at a time on each runner. Each architecture is measured on native hardware, without emulation.

## Read the results

The script warms the same build and its compressed blobs before timing the two exports, checks both exporter digests against the warmed result, and varies which format goes first. The per-phase table records what changed after export. The combined duration includes local registry transfer, which can vary independently of the handoff.

The final manifest digests must match. On x86_64 Monk, both generated VM archives must contain the exact same manifest served by the local registry. The summary records tar byte hashes too, since the wrapping tar metadata can vary separately from the image identity.

The layout path avoids wrapping the exported blobs in a tar for Skopeo to unpack into a temporary directory. It still does the Podman import, chunkah compression, Docker validation, and the final VM archive export. Compare the repeated phase timings across representatives before changing the production handoff. [Docker OCI exporter](https://docs.docker.com/build/exporters/oci-docker/) · [Skopeo OCI archive implementation](https://github.com/containers/image/blob/main/oci/archive/oci_transport.go#L173-L199)
