# Maintaining the OpenCode Docker image

This repo builds one OpenCode v2 image for `linux/amd64` and `linux/arm64`. Both platforms use Debian Bookworm, start in `/workspace`, and default to `sh`. Debian was chosen because Playwright’s bundled Chromium failed to launch on Alpine/ARM64; installing a distro browser is not an equivalent substitute.

## How the build is organized
- **Resolve versions once.** The [`Dockerfile`](Dockerfile) exports one file per floating dependency from `release-versions`. CI gives both native builders the same snapshot; a local build resolves its own. OpenCode tracks stable **v2**, the Go tools and Python CLIs track releases, and the templates track an exact commit from `main`. Dalfox and the Playwright stack are intentionally pinned.
- **Keep unrelated installs out of each other’s cache keys.** Each Go binary builds from source in its own stage and reads only its version file. Go module and compiler caches stay in BuildKit mounts, not exported image layers. The locked module mount prevents several heavy compiles from competing on small runners. A single binary or template update should not reinstall Python or download Chromium.
- **Preserve runtime paths.** The Python builder and runtime share a Debian base so the copied `/opt/venv` works. Browsers and templates live under `/opt` so mounting a volume over `/root` does not hide them.

## How releases are published
The [GitHub Actions workflow](.github/workflows/docker.yaml) replaced one x64 runner building both architectures with parallel native runners to avoid emulating the ARM64 compiler. Each job pushes by digest and runs the [smoke test](.github/scripts/smoke-image.sh) offline against that exact image and the shared snapshot. It checks versions, Python imports, the template revision, and an actual Chromium launch.

Only the publish job assembles the two tested digests. It verifies the candidate manifest before promoting the current `main` commit to `:latest`; an individual platform job must not write that tag.

## Validating changes
- Local build: `docker build -t opencode:local .`. Quick version check: `docker run --rm opencode:local -c 'opencode --version && playwright --version'`. This does not replace the full smoke test.
- When changing a pin or adding a dependency, update its build stage and smoke check together. For a floating release, also update the resolver so the two platforms cannot select different versions.
- To compare hosted build times, dispatch `benchmark-cold`, then `benchmark-warm` with `versions_run_id` set to the cold run’s ID. Benchmark runs use separate caches and publish candidate tags only. See [PLAN.md](PLAN.md) for the original 45+ minute CI report and measured **local** results; those local timings are not hosted CI timings.
