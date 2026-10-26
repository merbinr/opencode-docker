FROM ghcr.io/anomalyco/opencode:latest

USER root

# Install Chromium, tools, and runtimes (apk naturally skips already-installed packages)
RUN apk update && apk add --no-cache \
    chromium \
    nss \
    freetype \
    harfbuzz \
    ca-certificates \
    ttf-freefont \
    nodejs \
    npm \
    python3 \
    py3-pip \
    curl \
    jq \
    tmux \
    tar \
    gzip \
    bzip2 \
    xz \
    zip \
    unzip

# Direct Playwright to use Alpine's system Chromium binary
ENV PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1
ENV PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH=/usr/bin/chromium-browser

WORKDIR /workspace

# Install Playwright MCP globally only if not already installed
RUN npm list -g @playwright/mcp >/dev/null 2>&1 || npm install -g @playwright/mcp

ENTRYPOINT [ "sh" ]
