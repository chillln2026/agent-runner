# syntax=docker/dockerfile:1

ARG DEBIAN_RELEASE=trixie

FROM oven/bun:slim AS bun-source
FROM ghcr.io/astral-sh/uv:latest AS uv-source

FROM golang:${DEBIAN_RELEASE} AS go-source
RUN rm -rf /usr/local/go/test /usr/local/go/doc

FROM rust:slim-${DEBIAN_RELEASE} AS rust-source
RUN rustup component add clippy rustfmt \
    && rm -rf /usr/local/rustup/toolchains/*/share/doc \
              /usr/local/rustup/toolchains/*/share/man \
              /usr/local/rustup/tmp \
              /usr/local/rustup/downloads

# =========================================================
# Final image: 全量版（Debian Slim + Node/pnpm/Bun + uv/Python3 + Go + Rust + C/C++ 编译链 + Chromium/Playwright + gh + codex + agy）
# =========================================================
FROM node:current-${DEBIAN_RELEASE}-slim

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

ENV DEBIAN_FRONTEND=noninteractive \
    TERM=xterm-256color \
    BUN_INSTALL=/usr/local \
    UV_PYTHON_INSTALL_DIR=/root/.cache/uv/python \
    GOPATH=/go \
    RUSTUP_HOME=/usr/local/rustup \
    CARGO_HOME=/usr/local/cargo \
    CHROME_BIN=/usr/bin/chromium \
    PUPPETEER_EXECUTABLE_PATH=/usr/bin/chromium \
    PUPPETEER_SKIP_DOWNLOAD=true \
    PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH=/usr/bin/chromium \
    PATH="/root/.local/bin:/usr/local/cargo/bin:/usr/local/go/bin:/go/bin:${PATH}"

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    git \
    openssh-client \
    unzip \
    jq \
    ripgrep \
    fd-find \
    procps \
    lsof \
    netcat-openbsd \
    sqlite3 \
    gcc \
    g++ \
    libc6-dev \
    make \
    cmake \
    pkg-config \
    libssl-dev \
    python3 \
    chromium \
    fonts-wqy-zenhei \
    fonts-liberation \
    fonts-noto-color-emoji \
    dbus \
    gnome-keyring \
    libsecret-1-0 \
    libsecret-tools \
    && mkdir -p -m 755 /etc/apt/keyrings \
    && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update && apt-get install -y --no-install-recommends gh \
    && ln -sf /usr/bin/fdfind /usr/local/bin/fd \
    && rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/* /tmp/* \
              /usr/share/doc/* /usr/share/man/* /usr/share/info/* \
              /var/log/*.log /var/log/apt/* \
    && if [ -d /usr/share/locale ]; then \
           find /usr/share/locale -mindepth 1 -maxdepth 1 \
               ! -name 'en*' ! -name 'zh*' ! -name 'locale.alias' -exec rm -rf {} +; \
       fi \
    && for d in /usr/lib/chromium/locales /usr/share/chromium/locales; do \
           if [ -d "$d" ]; then \
               find "$d" -type f -name '*.pak' ! -name 'en-US.pak' ! -name 'zh-CN.pak' -delete; \
           fi; \
       done

COPY --from=bun-source /usr/local/bin/bun /usr/local/bin/bun
COPY --from=uv-source /uv /uvx /usr/local/bin/
COPY --from=go-source /usr/local/go /usr/local/go
COPY --from=rust-source /usr/local/rustup /usr/local/rustup
COPY --from=rust-source /usr/local/cargo /usr/local/cargo

RUN ln -sf /usr/local/bin/bun /usr/local/bin/bunx \
    && mkdir -p "$GOPATH/src" "$GOPATH/bin" "$GOPATH/pkg" "$CARGO_HOME/registry" "$CARGO_HOME/git" \
    && chmod -R 777 "$GOPATH" "$CARGO_HOME/registry" "$CARGO_HOME/git"

RUN PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 npm install -g --no-audit --no-fund @openai/codex pnpm playwright \
    && npm cache clean --force \
    && curl -fsSL https://antigravity.google/cli/install.sh | bash \
    && rm -rf /root/.npm /root/.cache/node /tmp/*

COPY --chmod=755 scripts/agent-entrypoint.sh /usr/local/bin/agent-entrypoint.sh

WORKDIR /workspace
ENTRYPOINT ["/usr/local/bin/agent-entrypoint.sh"]
CMD ["bash"]
