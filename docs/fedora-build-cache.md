# Measuring Fedora build cache reuse

`fedora-shared` uses the Fedora base, `build_files/build.sh`,
`build_files/shared/`, and `system_files/shared/`. Image name, overlay,
and version arguments only enter the build later. Change
`FEDORA_PACKAGE_REFRESH` to rebuild from live Fedora repositories with the
same base and source files. Use the same UTC date for a cache writer and
its consumers if they should share one day's package setup.

## GitHub Actions trial

The [cache trial workflow](../.github/workflows/fedora-cache-trial.yml)
runs separately from the image build and publish workflow. It adds no
dependencies to the production builds or the VM gates.

- Push `ci/matrix-fedora-cache` to run the trial before it reaches the
  default branch. One native job per release and architecture exports
  `fedora-shared` to an isolated `trial-fedora-shared-*` cache scope for
  that branch. GitHub makes manual dispatch available once the workflow
  is on the default branch. Only pushes to that exact trial branch and
  manual runs on the default branch can write these trial caches.
- The cold and warm jobs run the same bootc build and lint on separate
  native runners after the seed jobs. Each uses the first generic image
  in `images.toml` per release and architecture unless an image ID is
  specified on manual runs. For a cross-run comparison, dispatch with
  `seed` off on the same UTC date, using the ref with the seed or a branch
  that can read the default branch's seed. A cache miss builds from
  source. A failed warm solve retries with the shared stage cache
  disabled.
- Compare the durations of the seed, cold build, and warm build steps.
  Check the warm log for `CACHED` on the shared setup step. The cache
  report sums the bytes of new BuildKit entries on that ref during the
  trial. This estimates added storage and can include concurrent
  BuildKit writes. The job API reports queue delay separately. The trial
  measures the build and lint through their final step, without a final
  image export, chunkah, VM gates, signing, or publishing.

The pinned base, shared source, and UTC date must match for a hit.
A same-run matrix could begin before a seed finishes. Holding builds
until a seed completes would trade duplicate work for a new wait on the
critical path. Use measurements from both native architectures and
check how much repository cache quota the seed uses before choosing a
rollout.

## Local BuildKit comparison

Run from the repository root on each native architecture you want to
measure. These two fresh BuildKit builders use separate caches.

```bash
read -r release mirror digest < <(python3 -c '
import tomllib
with open("images.toml", "rb") as manifest:
    base = tomllib.load(manifest)["defaults"]
print(base["release"], base["base_mirror"], base["base_digest"])
')
cache_dir=$(mktemp -d)
seed_builder="fedora-seed-$$"
image_builder="fedora-image-$$"
docker buildx create --driver docker-container --name "$seed_builder"
docker buildx create --driver docker-container --name "$image_builder"
build_args=(--file Containerfile --progress=plain --output type=cacheonly
    --build-arg "BASE_IMAGE=$mirror" --build-arg "BASE_DIGEST=@$digest"
    --build-arg "RELEASE=$release")
refresh=$(date -u +%Y%m%d)

time docker buildx build --builder "$seed_builder" "${build_args[@]}" \
    --target fedora-shared --build-arg "FEDORA_PACKAGE_REFRESH=$refresh" \
    --cache-to "type=local,dest=$cache_dir,mode=max" .
time docker buildx build --builder "$image_builder" "${build_args[@]}" \
    --target bootc --build-arg "FEDORA_PACKAGE_REFRESH=$refresh" \
    --build-arg IMAGE_NAME=monk --build-arg "IMAGE_VERSION=$release.$refresh" \
    --cache-from "type=local,src=$cache_dir" .
```

The second log should mark the `fedora-shared` setup `CACHED` and run
Monk's variant setup and final checks. Use a fresh image builder for each
comparison. Run with `IMAGE_NAME=harbor` to check reuse across variants,
omit `--cache-from` for a cold build, or change only
`FEDORA_PACKAGE_REFRESH` to check that package setup runs again.
Compare the shared setup step's duration and the total build time,
including cache transfer. Remove the temporary builders and cache
directory when finished.
