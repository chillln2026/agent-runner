#!/usr/bin/env bash
set -euo pipefail

# 在无桌面容器内自动启动 D-Bus 会话并解锁 GNOME Keyring，用于持久化 agy 等 CLI 的 OAuth 凭据
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && command -v dbus-run-session >/dev/null 2>&1; then
  exec dbus-run-session -- "$0" "$@"
fi

if command -v gnome-keyring-daemon >/dev/null 2>&1; then
  export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/runtime-$(id -u)}"
  mkdir -p "$XDG_RUNTIME_DIR"
  chmod 700 "$XDG_RUNTIME_DIR" 2>/dev/null || true

  KEYRING_DIR="${HOME:-/root}/.local/share/keyrings"
  mkdir -p "$KEYRING_DIR"
  chmod 700 "$KEYRING_DIR" 2>/dev/null || true

  # 容器内 Keyring 解锁口令（需在首次创建与后续重启保持一致，可通过 AGENT_KEYRING_PASSWORD 自定义）
  KEYRING_PASS="${AGENT_KEYRING_PASSWORD:-agent-runner-keyring}"

  if keyring_env="$(printf '%s\n' "$KEYRING_PASS" | gnome-keyring-daemon --unlock --components=secrets 2>/dev/null)"; then
    eval "$keyring_env"
    export GNOME_KEYRING_CONTROL
  fi
  if start_env="$(gnome-keyring-daemon --start --components=secrets 2>/dev/null)"; then
    eval "$start_env"
    export GNOME_KEYRING_CONTROL
  fi
fi

exec "$@"
