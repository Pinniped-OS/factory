# Measuring Fedora build cache reuse

`fedora-shared` uses the Fedora base, `build_files/build.sh`,
`build_files/shared/`, and `system_files/shared/`. Image name, overlay,
and version arguments only enter the build later. Change
`FEDORA_PACKAGE_REFRESH` to rebuild from live Fedora repositories with the
same base and source files. Use the same UTC date for a cache writer and
its consumers if they should share one day's package setup.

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
