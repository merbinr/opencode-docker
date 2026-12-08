# syntax=docker/dockerfile:1

# Remote ADDs are checked for changes even on a warm local build. CI exports
# release-versions once and supplies it to both builders as a named context.
FROM --platform=$BUILDPLATFORM node:24-bookworm-slim AS resolve
WORKDIR /metadata
ADD https://proxy.golang.org/github.com/projectdiscovery/nuclei/v3/@latest nuclei.json
ADD https://proxy.golang.org/github.com/projectdiscovery/httpx/@latest httpx.json
ADD https://proxy.golang.org/github.com/projectdiscovery/subfinder/v2/@latest subfinder.json
ADD https://proxy.golang.org/github.com/projectdiscovery/katana/@latest katana.json
ADD https://proxy.golang.org/github.com/ffuf/ffuf/v2/@latest ffuf.json
ADD https://registry.npmjs.org/@opencode%2Fcli opencode.json
ADD https://pypi.org/pypi/bbot/json bbot.json
ADD https://pypi.org/pypi/sqlmap/json sqlmap.json
ADD https://api.github.com/repos/projectdiscovery/nuclei-templates/commits/main templates.json
RUN node --input-type=module <<'JS'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
const metadata = name => JSON.parse(readFileSync(`${name}.json`, 'utf8'));
mkdirSync('/versions');
function record(name, value, pattern) {
  if (typeof value !== 'string' || !pattern.test(value)) throw new Error(`Invalid ${name} release: ${value}`);
  writeFileSync(`/versions/${name}`, `${value}\n`);
}
for (const name of ['nuclei', 'httpx', 'subfinder', 'katana', 'ffuf'])
  record(name, metadata(name).Version, /^v\d+\.\d+\.\d+$/);
const stableV2 = Object.keys(metadata('opencode').versions).filter(version => /^2\.\d+\.\d+$/.test(version));
stableV2.sort((a, b) => a.localeCompare(b, 'en', { numeric: true }));
record('opencode', stableV2.at(-1), /^2\.\d+\.\d+$/);
for (const name of ['bbot', 'sqlmap']) record(name, metadata(name).info.version, /^\d+(?:\.\d+)+(?:\.post\d+)?$/);
record('templates', metadata('templates').sha, /^[0-9a-f]{40}$/);
JS

FROM scratch AS release-versions
COPY --from=resolve /versions/ /

FROM golang:1.26-bookworm AS go-base
ARG TARGETARCH
ENV CGO_ENABLED=0 GOBIN=/out GOTOOLCHAIN=auto

# Each stage keys on one version. A locked module mount limits the heavy Go
# compiles to one at a time per builder; neither cache is in an exported layer.
FROM go-base AS nuclei
COPY --from=release-versions /nuclei /version
RUN --mount=type=cache,target=/go/pkg/mod,sharing=locked --mount=type=cache,id=go-build-1.26-${TARGETARCH},target=/root/.cache/go-build \
    go install "github.com/projectdiscovery/nuclei/v3/cmd/nuclei@$(cat /version)"

# These modules require Go 1.27.4. Use that verified toolchain directly
# instead of looking up a newer patch on every fresh builder.
FROM go-base AS go-modern
ENV GOTOOLCHAIN=go1.27.4+auto

FROM go-modern AS httpx
COPY --from=release-versions /httpx /version
RUN --mount=type=cache,target=/go/pkg/mod,sharing=locked --mount=type=cache,id=go-build-1.27-${TARGETARCH},target=/root/.cache/go-build \
    go install "github.com/projectdiscovery/httpx/cmd/httpx@$(cat /version)"

FROM go-base AS subfinder
COPY --from=release-versions /subfinder /version
RUN --mount=type=cache,target=/go/pkg/mod,sharing=locked --mount=type=cache,id=go-build-1.26-${TARGETARCH},target=/root/.cache/go-build \
    go install "github.com/projectdiscovery/subfinder/v2/cmd/subfinder@$(cat /version)"

FROM go-modern AS katana
COPY --from=release-versions /katana /version
RUN --mount=type=cache,target=/go/pkg/mod,sharing=locked --mount=type=cache,id=go-build-1.27-${TARGETARCH},target=/root/.cache/go-build \
    if [ "$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)" -lt 3145728 ]; then export GOMAXPROCS=1 GOMEMLIMIT=900MiB; fi; \
    go install "github.com/projectdiscovery/katana/cmd/katana@$(cat /version)"

FROM go-base AS ffuf
COPY --from=release-versions /ffuf /version
RUN --mount=type=cache,target=/go/pkg/mod,sharing=locked --mount=type=cache,id=go-build-1.26-${TARGETARCH},target=/root/.cache/go-build \
    version="$(cat /version)" && go install -ldflags "-s -w -X github.com/ffuf/ffuf/v2/pkg/ffuf.VERSION=${version#v} -X github.com/ffuf/ffuf/v2/pkg/ffuf.VERSION_APPENDIX=" "github.com/ffuf/ffuf/v2@${version}"

FROM node:24-bookworm-slim AS runtime-base
RUN apt-get update && apt-get install -y --no-install-recommends \
    bash \
    ca-certificates \
    curl \
    wget \
    jq \
    nmap \
    tmux \
    tar \
    gzip \
    bzip2 \
    xz-utils \
    zip \
    unzip \
    p7zip-full \
    file \
    git \
    make \
    gcc \
    python3 \
    python3-dev \
    python3-venv \
    python3-pip \
    openssl \
    ripgrep \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /workspace

FROM runtime-base AS opencode
COPY --from=release-versions /opencode /version
RUN curl -fsSL https://opencode.ai/v2/install -o /tmp/install-opencode \
    && bash /tmp/install-opencode --version "$(cat /version)" --no-modify-path \
    && mv /root/.opencode/bin/opencode /usr/local/bin/opencode \
    && rm /tmp/install-opencode

FROM runtime-base AS python-tools
COPY --from=release-versions /bbot /sqlmap /versions/
RUN python3 -m venv /opt/venv \
    && /opt/venv/bin/pip install --no-cache-dir --upgrade pip \
    && /opt/venv/bin/pip install --no-cache-dir \
        "bbot==$(cat /versions/bbot)" "sqlmap==$(cat /versions/sqlmap)" requests beautifulsoup4 lxml urllib3

FROM --platform=$BUILDPLATFORM runtime-base AS templates
COPY --from=release-versions /templates /opt/nuclei-templates/.source-revision
RUN revision="$(cat /opt/nuclei-templates/.source-revision)" \
    && curl -fsSL "https://codeload.github.com/projectdiscovery/nuclei-templates/tar.gz/${revision}" -o /tmp/templates.tar.gz \
    && tar -xzf /tmp/templates.tar.gz --strip-components=1 -C /opt/nuclei-templates \
    && rm /tmp/templates.tar.gz

FROM runtime-base AS runtime
ARG TARGETARCH

RUN set -eux; \
    case "${TARGETARCH:-$(uname -m)}" in \
        amd64|x86_64)  deb_arch='x86_64' ;; \
        arm64|aarch64) deb_arch='aarch64' ;; \
        *) echo "unsupported architecture: ${TARGETARCH:-$(uname -m)}" >&2; exit 1 ;; \
    esac; \
    dalfox_asset="dalfox-v3.2.4-linux-${deb_arch}.deb"; \
    curl -fsSL "https://github.com/hahwul/dalfox/releases/download/v3.2.4/${dalfox_asset}" -o "/tmp/${dalfox_asset}"; \
    curl -fsSL "https://github.com/hahwul/dalfox/releases/download/v3.2.4/${dalfox_asset}.sha256" -o /tmp/dalfox_checksums.txt; \
    grep " ${dalfox_asset}$" /tmp/dalfox_checksums.txt | sed "s| .*|  /tmp/${dalfox_asset}|" | sha256sum -c -; \
    apt-get update && apt-get install -y --no-install-recommends "/tmp/${dalfox_asset}"; \
    rm -f "/tmp/${dalfox_asset}" /tmp/dalfox_checksums.txt; \
    rm -rf /var/lib/apt/lists/*

# ---------------------------------------------------------------------------
# Playwright stack (pinned) + Chromium bundled by Playwright
# `--with-deps` installs Chromium's own system dependencies via apt
# Browsers live under /opt so they survive a mounted /root volume at runtime
# ---------------------------------------------------------------------------
ENV PLAYWRIGHT_BROWSERS_PATH=/opt/ms-playwright
ENV NODE_PATH=/usr/local/lib/node_modules

RUN npm install -g \
      playwright@1.65.1 \
      @playwright/mcp@0.0.86 \
      @playwright/cli@0.1.25 \
    && playwright install --with-deps chromium

ENV PATH="/opt/venv/bin:${PATH}"
ENV NUCLEI_TEMPLATES_DIR=/opt/nuclei-templates
COPY --link --from=opencode /usr/local/bin/opencode /usr/local/bin/opencode
COPY --link --from=python-tools /opt/venv/ /opt/venv/
COPY --link --from=nuclei /out/ /usr/local/bin/
COPY --link --from=httpx /out/ /usr/local/bin/
COPY --link --from=subfinder /out/ /usr/local/bin/
COPY --link --from=katana /out/ /usr/local/bin/
COPY --link --from=ffuf /out/ /usr/local/bin/
COPY --link --from=templates /opt/nuclei-templates/ /opt/nuclei-templates/
ENTRYPOINT [ "sh" ]
