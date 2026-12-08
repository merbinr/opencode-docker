# OpenCode v2 authorized-pentest toolkit (multi-stage)
#
# Stage 1 compiles the Go-based security tools from source; stage 2 is the
# runtime image. Installations use apt, pip, npm and official installer
# scripts wherever possible. Tool versions are always latest at build time.

# =========================================================================
# Stage 1 — go-tools: compile the latest Go tools from source
# (CGO_ENABLED=0 produces static binaries for amd64 + arm64; GOTOOLCHAIN=auto
# lets each tool pick the Go version it requires, from 1.26 upward)
# =========================================================================
FROM golang:1.26-bookworm AS go-tools

ENV CGO_ENABLED=0
ENV GOBIN=/out
ENV GOTOOLCHAIN=auto

RUN go install github.com/projectdiscovery/nuclei/v3/cmd/nuclei@latest && \
    go install github.com/projectdiscovery/httpx/cmd/httpx@latest && \
    go install github.com/projectdiscovery/subfinder/v2/cmd/subfinder@latest && \
    go install github.com/projectdiscovery/katana/cmd/katana@latest && \
    ffuf_version="$(curl -fsSL https://api.github.com/repos/ffuf/ffuf/releases/latest \
        | grep -o '"tag_name": *"[^"]*"' | cut -d'"' -f4 | sed 's/^v//')" && \
    git clone --depth 1 --branch "v${ffuf_version}" https://github.com/ffuf/ffuf.git /src/ffuf && \
    cd /src/ffuf && \
    go build -ldflags "-s -w -X github.com/ffuf/ffuf/v2/pkg/ffuf.VERSION=${ffuf_version} -X github.com/ffuf/ffuf/v2/pkg/ffuf.VERSION_APPENDIX=" -o /out/ffuf

# =========================================================================
# Stage 2 — final image
# =========================================================================
FROM node:24-bookworm-slim

USER root

# ---------------------------------------------------------------------------
# System packages via apt
# ---------------------------------------------------------------------------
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

# ---------------------------------------------------------------------------
# OpenCode v2 via the official install script (latest version)
# ---------------------------------------------------------------------------
RUN curl -fsSL https://opencode.ai/v2/install | bash -s -- --no-modify-path \
    && install -m 755 /root/.opencode/bin/opencode /usr/local/bin/opencode \
    && rm -rf /root/.opencode

# ---------------------------------------------------------------------------
# Go tools compiled in stage 1 (nuclei, httpx, subfinder, katana, ffuf)
# ---------------------------------------------------------------------------
COPY --from=go-tools /out/ /usr/local/bin/

# ---------------------------------------------------------------------------
# dalfox v3.2.4 (Rust) via its official .deb, checksum-verified
# ---------------------------------------------------------------------------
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

# ---------------------------------------------------------------------------
# Python tooling — isolated venv (first on PATH) so bbot can pip-install
# its module dependencies at runtime without touching the system interpreter
# ---------------------------------------------------------------------------
ENV PATH="/opt/venv/bin:${PATH}"

RUN python3 -m venv /opt/venv \
    && /opt/venv/bin/pip install --no-cache-dir --upgrade pip \
    && /opt/venv/bin/pip install --no-cache-dir \
        bbot \
        sqlmap \
        requests \
        beautifulsoup4 \
        lxml \
        urllib3

# ---------------------------------------------------------------------------
# nuclei-templates — tracking the main branch (fresh templates at build time)
# ---------------------------------------------------------------------------
RUN set -eux; \
    mkdir -p /opt/nuclei-templates; \
    curl -fsSL "https://codeload.github.com/projectdiscovery/nuclei-templates/tar.gz/refs/heads/main" -o /tmp/nuclei-templates.tar.gz; \
    tar -xzf /tmp/nuclei-templates.tar.gz --strip-components=1 -C /opt/nuclei-templates; \
    rm -f /tmp/nuclei-templates.tar.gz

ENV NUCLEI_TEMPLATES_DIR=/opt/nuclei-templates

ENTRYPOINT [ "sh" ]
