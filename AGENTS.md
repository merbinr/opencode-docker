# Maintaining the OpenCode Docker image

This repo builds one OpenCode v2 image for `linux/amd64` and `linux/arm64`. Both platforms use Debian Bookworm, start in `/workspace`, and default to `sh`. Debian was chosen because Playwright’s bundled Chromium failed to launch on Alpine/ARM64; installing a distro browser is not an equivalent substitute.

## How the build is organized
- **Resolve versions once.** The [`Dockerfile`](Dockerfile) resolves releases on the build platform. Both targets read the same `release-versions` stage. OpenCode tracks stable **v2**, the Go tools and Python CLIs track releases, and the templates track an exact commit from `main`. Dalfox and the Playwright stack are intentionally pinned.
- **Download the target binaries.** `release-tools` runs on the builder CPU but selects Linux archives using `TARGETARCH`. Each archive must match exactly one entry in its publisher’s SHA-256 list. Do not silently downgrade or compile a missing release. Keep tool and template changes independent of the Python and Chromium layers.
- **Use Python wheels.** Package BBOT’s source-only `wordninja` dependency once as a universal wheel. Install the remaining dependencies as wheels for the target Python ABI. If resolution fails after a version change, check wheel availability on both platforms.
- **Preserve runtime paths.** The Python builder and runtime share a Debian base so the copied `/opt/venv` works. Browsers and templates live under `/opt` so mounting a volume over `/root` does not hide them.

## How releases are published
The [workflow](.github/workflows/docker.yaml) builds both platforms and pushes them directly to Docker Hub as `:latest` on pushes or manual runs on `main`. Documentation-only pushes are skipped.

Local build: `docker build -t opencode:local .`.
