# syntax=docker/dockerfile:1

ARG DEBIAN_RELEASE=trixie

FROM oven/bun:slim AS bun-source
FROM ghcr.io/astral-sh/uv:latest AS uv-source

FROM golang:${DEBIAN_RELEASE} AS go-source
RUN rm -rf /usr/local/go/test /usr/local/go/doc

FROM rust:slim-${DEBIAN_RELEASE} AS rust-source
RUN rustup component add clippy rustfmt \
    && rm -rf /usr/local/rustup/toolchains/*/share/doc

# =========================================================
# Final image: 全量版（Debian Slim + Node + Bun + uv + Go + Rust + C 编译链 + gh + codex + agy）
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
    gcc \
    libc6-dev \
    make \
    pkg-config \
    libssl-dev \
    && mkdir -p -m 755 /etc/apt/keyrings \
    && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update && apt-get install -y --no-install-recommends gh \
    && ln -sf /usr/bin/fdfind /usr/local/bin/fd \
    && rm -rf /var/lib/apt/lists/* /tmp/*

COPY --from=bun-source /usr/local/bin/bun /usr/local/bin/bun
COPY --from=uv-source /uv /uvx /usr/local/bin/
COPY --from=go-source /usr/local/go /usr/local/go
COPY --from=rust-source /usr/local/rustup /usr/local/rustup
COPY --from=rust-source /usr/local/cargo /usr/local/cargo

RUN ln -sf /usr/local/bin/bun /usr/local/bin/bunx \
    && mkdir -p "$GOPATH/src" "$GOPATH/bin" "$GOPATH/pkg" "$CARGO_HOME/registry" "$CARGO_HOME/git" \
    && chmod -R 777 "$GOPATH" "$CARGO_HOME"

RUN npm install -g @openai/codex \
    && npm cache clean --force \
    && curl -fsSL https://antigravity.google/cli/install.sh | bash \
    && rm -rf /root/.npm /tmp/*

WORKDIR /workspace
CMD ["bash"]
