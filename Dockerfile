# syntax=docker/dockerfile:1

# Both target images use the same release metadata resolved on the build platform.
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

FROM --platform=$BUILDPLATFORM debian:bookworm-slim AS download-base
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl unzip \
    && rm -rf /var/lib/apt/lists/*

FROM download-base AS release-tools
ARG TARGETARCH
COPY --from=release-versions /nuclei /httpx /subfinder /katana /ffuf /versions/
RUN <<'SH'
set -eu
case "$TARGETARCH" in amd64|arm64) ;; *) echo "Unsupported architecture: $TARGETARCH" >&2; exit 1 ;; esac
mkdir /out
cd /tmp
for tool in nuclei httpx subfinder katana ffuf; do
    tag=$(cat "/versions/$tool")
    version=${tag#v}
    echo "Downloading $tool $tag for linux/$TARGETARCH" >&2
    repository="projectdiscovery/$tool"
    extension=zip
    checksums="${tool}_${version}_checksums.txt"
    case "$tool" in
        katana) checksums="katana-${version}-checksums.txt" ;;
        ffuf) repository=ffuf/ffuf; extension=tar.gz ;;
    esac
    archive="${tool}_${version}_linux_${TARGETARCH}.${extension}"
    release_url="https://github.com/$repository/releases/download/$tag"
    curl -fsSL --retry 3 "$release_url/$archive" -o "$archive"
    curl -fsSL --retry 3 "$release_url/$checksums" -o checksums.txt
    awk -v file="$archive" 'NF == 2 && ($2 == file || $2 == "*" file) {print $1 "  " file; matches++}
        END {if (matches != 1) {print "Expected one checksum for " file > "/dev/stderr"; exit 1}}' \
        checksums.txt > archive.sha256
    sha256sum --strict -c archive.sha256
    case "$extension" in
        zip) unzip -p "$archive" "$tool" > "/out/$tool" ;;
        tar.gz) tar -xOzf "$archive" "$tool" > "/out/$tool" ;;
    esac
    chmod 0755 "/out/$tool"
    rm "$archive" checksums.txt archive.sha256
done
SH

# BBOT's one source-only dependency is Python + data. This wheel is shared by
# both targets; native Python extensions must come from platform wheels.
FROM --platform=$BUILDPLATFORM python:3.11-slim-bookworm AS universal-wheel
RUN printf '%s\n' 'wordninja==2.0.0 --hash=sha256:1a1cc7ec146ad19d6f71941ee82aef3d31221700f0d8bf844136cf8df79d281a' \
    | python -m pip wheel --no-cache-dir --no-deps --require-hashes -r /dev/stdin -w /wheels \
    && test -f /wheels/wordninja-2.0.0-py3-none-any.whl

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
RUN --mount=type=bind,from=universal-wheel,source=/wheels,target=/wheels \
    python3 -m venv /opt/venv \
    && /opt/venv/bin/pip install --only-binary=:all: --no-cache-dir --upgrade pip \
    && /opt/venv/bin/pip install --only-binary=:all: --find-links=/wheels --no-cache-dir \
        "bbot==$(cat /versions/bbot)" "sqlmap==$(cat /versions/sqlmap)" requests beautifulsoup4 lxml urllib3

FROM download-base AS templates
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
COPY --link --from=release-tools /out/ /usr/local/bin/
COPY --link --from=templates /opt/nuclei-templates/ /opt/nuclei-templates/
ENTRYPOINT [ "bash" ]
