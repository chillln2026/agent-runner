#!/usr/bin/env bash
set -euo pipefail

# =========================================================
# Agent Runner 一键安装 / 更新 / 卸载 / 诊断 / 运行脚本
# 仓库：https://github.com/chillln2026/agent-runner
# =========================================================

REPO_OWNER="${AGENT_RUNNER_REPO_OWNER:-chillln2026}"
REPO_NAME="${AGENT_RUNNER_REPO_NAME:-agent-runner}"
REPO_BRANCH="${AGENT_RUNNER_BRANCH:-main}"
REPO_RAW_URL="${AGENT_RUNNER_RAW_URL:-https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${REPO_BRANCH}}"

INSTALL_DIR="${AGENT_RUNNER_HOME:-/opt/agent-runner}"
[ "$INSTALL_DIR" != "/" ] && INSTALL_DIR="${INSTALL_DIR%/}"
DEFAULT_DATA_DIR="${AGENT_DATA_DIR:-${INSTALL_DIR}/data}"
[ "$DEFAULT_DATA_DIR" != "/" ] && DEFAULT_DATA_DIR="${DEFAULT_DATA_DIR%/}"
IMAGE_REPO="${AGENT_RUNNER_IMAGE_REPO:-ghcr.io/${REPO_OWNER}/${REPO_NAME}}"
COMPOSE_PROJECT="agent-runner"

ASSUME_YES=false
PURGE_MODE=false
USE_LOCAL=false

# ---------- 终端输出 ----------
if [ -t 1 ]; then
  C_RESET='\033[0m'
  C_BLUE='\033[1;34m'
  C_GREEN='\033[1;32m'
  C_YELLOW='\033[1;33m'
  C_RED='\033[1;31m'
  C_DIM='\033[2m'
else
  C_RESET=''
  C_BLUE=''
  C_GREEN=''
  C_YELLOW=''
  C_RED=''
  C_DIM=''
fi

info() { printf "%b[INFO]%b %s\n" "$C_BLUE" "$C_RESET" "$*"; }
ok()   { printf "%b[ OK ]%b %s\n" "$C_GREEN" "$C_RESET" "$*"; }
warn() { printf "%b[WARN]%b %s\n" "$C_YELLOW" "$C_RESET" "$*"; }
err()  { printf "%b[ERR ]%b %s\n" "$C_RED" "$C_RESET" "$*" >&2; }

# ---------- 交互输入与确认（兼容 curl | bash） ----------
can_open_tty() {
  ( exec < /dev/tty ) 2>/dev/null
}

has_tty() {
  [ -t 0 ] || can_open_tty
}

read_input() {
  local prompt="$1"
  local __var_name="$2"
  local val=""

  if [ -t 0 ]; then
    if ! read -r -p "$prompt" val; then
      printf -v "$__var_name" ''
      return 1
    fi
  elif can_open_tty; then
    if ! read -r -p "$prompt" val < /dev/tty; then
      printf -v "$__var_name" ''
      return 1
    fi
  else
    if ! read -r -p "$prompt" val; then
      printf -v "$__var_name" ''
      return 1
    fi
  fi
  val="${val%$'\r'}"
  printf -v "$__var_name" '%s' "$val"
  return 0
}

read_secret() {
  local prompt="$1"
  local __var_name="$2"
  local val=""

  if [ -t 0 ]; then
    if ! read -r -s -p "$prompt" val; then
      printf "\n"
      printf -v "$__var_name" ''
      return 1
    fi
    printf "\n"
  elif can_open_tty; then
    if ! read -r -s -p "$prompt" val < /dev/tty; then
      printf "\n" > /dev/tty 2>/dev/null || printf "\n"
      printf -v "$__var_name" ''
      return 1
    fi
    printf "\n" > /dev/tty 2>/dev/null || printf "\n"
  else
    if ! read -r val; then
      printf -v "$__var_name" ''
      return 1
    fi
  fi
  val="${val%$'\r'}"
  printf -v "$__var_name" '%s' "$val"
  return 0
}

mask_secret() {
  local s="$1"
  local len=${#s}
  if [ "$len" -eq 0 ]; then
    printf '(未设置)'
  elif [ "$len" -le 8 ]; then
    printf '****'
  else
    printf '%s...%s' "${s:0:4}" "${s:len-4:4}"
  fi
}

toml_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  printf '%s' "$s"
}

read_toml_val() {
  local file="$1"
  local key="$2"
  if [ -f "$file" ]; then
    grep -E "^[[:space:]]*${key}[[:space:]]*=" "$file" | head -n 1 \
      | sed -E "s/^[[:space:]]*${key}[[:space:]]*=[[:space:]]*//; s/[[:space:]]+#.*$//; s/^\"//; s/\"$//; s/^'//; s/'$//" || true
  fi
}

pause_menu() {
  local _dummy=""
  printf "\n"
  read_input "按回车键返回菜单..." _dummy || true
}

confirm() {
  local prompt="$1"
  local default="${2:-N}"
  local reply=""

  if [ "$ASSUME_YES" = "true" ]; then
    return 0
  fi

  if has_tty; then
    read_input "${prompt} " reply || reply=""
  else
    reply="$default"
  fi

  reply="${reply:-$default}"
  case "$reply" in
    [Yy]|[Yy][Ee][Ss]) return 0 ;;
    *) return 1 ;;
  esac
}

run_as_root() {
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo "$@"
  else
    err "需要 root 权限执行：$*（未找到 sudo）"
    return 1
  fi
}

ensure_dir_writable() {
  local dir="$1"
  if [ -d "$dir" ]; then
    if [ -w "$dir" ]; then
      return 0
    fi
    if [ "$(id -u)" -ne 0 ]; then
      warn "目录 ${dir} 当前用户无写权限，尝试使用管理员权限调整归属..."
      run_as_root chown -R "$(id -u):$(id -g)" "$dir"
      return 0
    fi
  fi

  if mkdir -p "$dir" 2>/dev/null; then
    return 0
  fi

  info "创建目录需要管理员权限：${dir}"
  run_as_root mkdir -p "$dir"
  if [ "$(id -u)" -ne 0 ]; then
    run_as_root chown -R "$(id -u):$(id -g)" "$dir"
  fi
}

remove_path_safe() {
  local target="$1"
  if [ -z "$target" ] || [ "$target" = "/" ]; then
    err "拒绝删除非法路径：${target:-<empty>}"
    return 1
  fi
  if [ ! -e "$target" ] && [ ! -L "$target" ]; then
    return 0
  fi
  if ! rm -rf "$target" 2>/dev/null; then
    run_as_root rm -rf "$target"
  fi
}

is_subpath_or_same() {
  local child="${1%/}"
  local parent="${2%/}"
  [ "$child" = "$parent" ] || [ "${child#"${parent}/"}" != "$child" ]
}

# ---------- 基础工具 ----------
detect_os_arch() {
  OS_NAME="$(uname -s)"
  ARCH_RAW="$(uname -m)"
  case "$ARCH_RAW" in
    x86_64|amd64)  ARCH_NORM="amd64" ;;
    aarch64|arm64) ARCH_NORM="arm64" ;;
    *)             ARCH_NORM="$ARCH_RAW" ;;
  esac
}

download_url() {
  local url="$1"
  local dest="$2"
  local tmp="${dest}.tmp.$$"

  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$url" -o "$tmp"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO "$tmp" "$url"
  else
    err "未检测到 curl 或 wget，无法下载文件：$url"
    return 1
  fi

  mv -f "$tmp" "$dest"
}

get_local_repo_dir() {
  local script_path="${BASH_SOURCE[0]:-}"
  if [ -n "$script_path" ] && [ -f "$script_path" ]; then
    local dir
    dir="$(cd "$(dirname "$script_path")" && pwd)"
    if [ -f "${dir}/docker-compose.yml" ] && [ -f "${dir}/Dockerfile" ]; then
      printf '%s' "$dir"
      return 0
    fi
  fi
  if [ -f "./docker-compose.yml" ] && [ -f "./Dockerfile" ]; then
    pwd
    return 0
  fi
  return 1
}

fetch_asset() {
  local rel_path="$1"
  local dest="$2"
  local prefer_remote="${3:-false}"
  local local_dir=""

  if [ "$prefer_remote" = "false" ] || [ "$USE_LOCAL" = "true" ]; then
    if local_dir="$(get_local_repo_dir 2>/dev/null)" && [ -f "${local_dir}/${rel_path}" ]; then
      cp -f "${local_dir}/${rel_path}" "$dest"
      return 0
    fi
  fi

  download_url "${REPO_RAW_URL}/${rel_path}" "$dest"
}

load_env_var() {
  local key="$1"
  local default_val="${2:-}"
  local env_file="${INSTALL_DIR}/.env"

  if [ -f "$env_file" ]; then
    local val
    val="$(grep -E "^[[:space:]]*${key}=" "$env_file" | tail -n 1 | sed -E "s/^[[:space:]]*${key}=//; s/^['\"]//; s/['\"]$//")" || true
    if [ -n "$val" ]; then
      printf '%s' "$val"
      return 0
    fi
  fi
  printf '%s' "$default_val"
}

set_env_var() {
  local key="$1"
  local val="$2"
  local env_file="${INSTALL_DIR}/.env"
  local tmp="${env_file}.tmp.$$"

  if [ -f "$env_file" ] && grep -qE "^[[:space:]]*${key}=" "$env_file"; then
    awk -v k="$key" -v v="$val" '
      $0 ~ "^[[:space:]]*" k "=" { print k "=" v; next }
      { print }
    ' "$env_file" > "$tmp"
    mv -f "$tmp" "$env_file"
  else
    printf '%s=%s\n' "$key" "$val" >> "$env_file"
  fi
}

# ---------- Docker 与环境检测 ----------
check_docker() {
  local allow_install="${1:-false}"

  if ! command -v docker >/dev/null 2>&1; then
    warn "未检测到 Docker。"
    if [ "$allow_install" = "true" ] && [ "$OS_NAME" = "Linux" ]; then
      if confirm "是否自动使用官方脚本安装 Docker？[Y/n]" "Y"; then
        info "正在安装 Docker..."
        if command -v curl >/dev/null 2>&1; then
          curl -fsSL https://get.docker.com | run_as_root sh
        elif command -v wget >/dev/null 2>&1; then
          wget -qO- https://get.docker.com | run_as_root sh
        else
          err "缺少 curl/wget，无法自动安装 Docker。"
          return 1
        fi
        if command -v systemctl >/dev/null 2>&1; then
          run_as_root systemctl enable --now docker >/dev/null 2>&1 || true
        fi
        if [ "$(id -u)" -ne 0 ] && getent group docker >/dev/null 2>&1; then
          run_as_root usermod -aG docker "$USER" >/dev/null 2>&1 || true
          warn "已将当前用户 ${USER} 加入 docker 组，如后续提示权限不足请执行：newgrp docker 或重新登录。"
        fi
        ok "Docker 安装完成。"
      else
        err "已取消 Docker 安装，请先安装 Docker 后再重试。"
        return 1
      fi
    elif [ "$OS_NAME" = "Darwin" ]; then
      err "macOS 请先安装 Docker Desktop 或 OrbStack（例如：brew install --cask orbstack）。"
      return 1
    else
      err "请先安装 Docker Engine：https://docs.docker.com/engine/install/"
      return 1
    fi
  else
    ok "Docker 已安装：$(docker --version)"
  fi

  # 检测 Docker Daemon 与权限
  local docker_err=""
  if ! docker_err="$(docker info 2>&1 >/dev/null)"; then
    if printf '%s' "$docker_err" | grep -qi "permission denied"; then
      err "当前用户无权限访问 Docker Socket。"
      info "请执行：sudo usermod -aG docker \"\$USER\" && newgrp docker"
      return 1
    fi
    if [ "$allow_install" = "true" ] && [ "$OS_NAME" = "Linux" ] && command -v systemctl >/dev/null 2>&1; then
      warn "Docker 服务未运行，尝试启动..."
      run_as_root systemctl start docker >/dev/null 2>&1 || true
    fi
    if ! docker info >/dev/null 2>&1; then
      err "Docker Daemon 未运行，请先启动 Docker 服务后再重试。"
      return 1
    fi
  fi
  ok "Docker Daemon 运行正常。"

  # 检测 Docker Compose v2
  if ! docker compose version >/dev/null 2>&1; then
    err "未检测到 Docker Compose v2（docker compose 插件）。请安装 docker-compose-plugin。"
    return 1
  fi
  local compose_ver
  compose_ver="$(docker compose version --short 2>/dev/null || docker compose version)"
  ok "Docker Compose v2 已就绪：${compose_ver}"
}

check_git_and_gh() {
  local interactive_fix="${1:-false}"
  local host_home
  host_home="$(load_env_var HOST_HOME "$HOME")"

  # 检查 Git 配置文件是否被误创建为目录
  local f
  for f in "${host_home}/.gitconfig" "${host_home}/.git-credentials"; do
    if [ -d "$f" ]; then
      warn "检测到 ${f} 是一个目录而非文件（通常由 Docker 挂载空路径自动生成），会导致容器内 Git 报错！"
      if [ "$interactive_fix" = "true" ] && [ -z "$(ls -A "$f" 2>/dev/null)" ]; then
        if confirm "检测到 ${f} 为空目录，是否自动修复为占位文件？[Y/n]" "Y"; then
          rmdir "$f" && touch "$f"
          ok "已自动修复为文件：${f}"
        else
          info "手动修复命令：rmdir \"${f}\" && touch \"${f}\""
        fi
      else
        info "修复建议：rmdir \"${f}\" && touch \"${f}\""
      fi
    elif [ -f "$f" ]; then
      ok "Git 配置文件就绪：${f}"
    else
      if [ "$interactive_fix" = "true" ]; then
        touch "$f"
        ok "已初始化占位文件：${f}"
      else
        warn "尚未创建文件：${f}（首次运行前需 touch 创建占位文件）"
      fi
    fi
  done

  # 检查 GitHub CLI (gh) 登录状态
  if command -v gh >/dev/null 2>&1; then
    if gh auth status >/dev/null 2>&1; then
      ok "宿主机 gh 已登录（容器将自动只读复用 ${host_home}/.config/gh）。"
    else
      warn "宿主机已安装 gh，但尚未登录。"
      if [ "$interactive_fix" = "true" ] && has_tty; then
        if confirm "是否现在执行 gh auth login 登录 GitHub？[y/N]" "N"; then
          if [ -t 0 ]; then
            gh auth login || warn "gh 登录未完成，可稍后自行执行 gh auth login。"
          else
            gh auth login < /dev/tty > /dev/tty 2>&1 || warn "gh 登录未完成，可稍后自行执行 gh auth login。"
          fi
        else
          info "跳过 gh 登录（也可稍后执行 gh auth login 或在 ${INSTALL_DIR}/.env 中配置 GH_TOKEN）。"
        fi
      else
        info "提示：可执行 gh auth login 登录，或在 ${INSTALL_DIR}/.env 中配置 GH_TOKEN。"
      fi
    fi
  else
    if [ -f "${host_home}/.config/gh/hosts.yml" ]; then
      ok "检测到已有 gh 凭据目录：${host_home}/.config/gh"
    else
      info "宿主机未安装 gh（容器内已内置 gh；如需 GitHub 认证可在 ${INSTALL_DIR}/.env 中设置 GH_TOKEN）。"
    fi
  fi
}

prepare_files_and_dirs() {
  local prefer_remote="${1:-false}"
  local default_image="${IMAGE_REPO}:latest"

  ensure_dir_writable "$INSTALL_DIR"
  fetch_asset "docker-compose.yml" "${INSTALL_DIR}/docker-compose.yml" "$prefer_remote"
  fetch_asset ".env.example" "${INSTALL_DIR}/.env.example" "$prefer_remote"
  fetch_asset "codex/config.toml.example" "${INSTALL_DIR}/codex-config.toml.example" "$prefer_remote" 2>/dev/null || true

  if [ ! -f "${INSTALL_DIR}/.env" ]; then
    cp "${INSTALL_DIR}/.env.example" "${INSTALL_DIR}/.env"
    set_env_var "HOST_HOME" "$HOME"
    set_env_var "AGENT_DATA_DIR" "$DEFAULT_DATA_DIR"
    set_env_var "AGENT_IMAGE" "$default_image"
    chmod 600 "${INSTALL_DIR}/.env" 2>/dev/null || true
    ok "已生成配置文件：${INSTALL_DIR}/.env"
  else
    local current_image
    current_image="$(load_env_var AGENT_IMAGE "$default_image")"
    if [ "$current_image" = "${IMAGE_REPO}:slim" ] || [ "$current_image" = "${IMAGE_REPO}:full" ]; then
      set_env_var "AGENT_IMAGE" "$default_image"
      chmod 600 "${INSTALL_DIR}/.env" 2>/dev/null || true
      warn "检测到旧版镜像标签（${current_image}），已自动切换为全量版：${default_image}"
    else
      ok "已保留现有配置文件：${INSTALL_DIR}/.env"
    fi
  fi

  local host_home data_dir
  host_home="$(load_env_var HOST_HOME "$HOME")"
  data_dir="$(load_env_var AGENT_DATA_DIR "$DEFAULT_DATA_DIR")"

  ensure_dir_writable "$data_dir"
  mkdir -p "${data_dir}/codex" "${data_dir}/gemini" "${data_dir}/keyrings" "${host_home}/.config/gh"
  chmod 700 "${data_dir}/keyrings" 2>/dev/null || true
  ok "持久化目录就绪：${data_dir}/{codex,gemini,keyrings}"
}

install_cli_binary() {
  local prefer_remote="${1:-false}"
  local target_script="${INSTALL_DIR}/agent-runner.sh"

  fetch_asset "install.sh" "$target_script" "$prefer_remote"
  chmod +x "$target_script"

  local bin_dir=""
  if [ -w "/usr/local/bin" ]; then
    bin_dir="/usr/local/bin"
    ln -sf "$target_script" "${bin_dir}/agent-runner"
  elif [ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1 && confirm "是否将命令链接至 /usr/local/bin/agent-runner（需要 sudo）？[Y/n]" "Y"; then
    bin_dir="/usr/local/bin"
    sudo ln -sf "$target_script" "${bin_dir}/agent-runner"
  else
    bin_dir="${HOME}/.local/bin"
    mkdir -p "$bin_dir"
    ln -sf "$target_script" "${bin_dir}/agent-runner"
  fi

  ok "已安装命令：${bin_dir}/agent-runner"
  case ":${PATH}:" in
    *":${bin_dir}:"*) ;;
    *)
      warn "${bin_dir} 尚未加入 PATH，请将以下内容写入 ~/.bashrc 或 ~/.zshrc："
      printf '  export PATH="%s:$PATH"\n' "$bin_dir"
      ;;
  esac
}

compose_exec() {
  docker compose \
    -p "$COMPOSE_PROJECT" \
    --project-directory "$INSTALL_DIR" \
    -f "${INSTALL_DIR}/docker-compose.yml" \
    "$@"
}

pull_image() {
  local image
  image="$(load_env_var AGENT_IMAGE "${IMAGE_REPO}:latest")"
  info "正在拉取镜像：${image}（架构：${ARCH_NORM}）..."
  if ! compose_exec pull; then
    err "镜像拉取失败：${image}"
    info "如仓库为私有包，请先登录 GHCR：echo \"\$GH_PAT\" | docker login ghcr.io -u <github-user> --password-stdin"
    return 1
  fi
  ok "镜像拉取完成：${image}"
}

# ---------- 子命令实现 ----------
cmd_install() {
  detect_os_arch
  info "开始安装 Agent Runner（系统：${OS_NAME} / ${ARCH_NORM}）"

  check_docker "true"
  prepare_files_and_dirs "false"
  check_git_and_gh "true"
  install_cli_binary "false"
  pull_image

  local data_dir
  data_dir="$(load_env_var AGENT_DATA_DIR "$DEFAULT_DATA_DIR")"
  printf "\n%b安装完成！现在可在任意项目目录直接运行：%b\n" "$C_GREEN" "$C_RESET"
  printf "  agent-runner codex          # 启动 OpenAI Codex CLI\n"
  printf "  agent-runner agy            # 启动 Antigravity CLI\n"
  printf "  agent-runner shell          # 进入容器 Bash 终端\n"
  printf "  agent-runner doctor         # 检查运行环境与登录状态\n"
  printf "  agent-runner update         # 更新脚本与最新镜像\n"
  printf "  agent-runner uninstall      # 卸载 Agent Runner\n"
  printf "\n%b统一存放目录：%b%s\n" "$C_DIM" "$C_RESET" "$INSTALL_DIR"
  printf "%b配置文件路径：%b%s/.env\n" "$C_DIM" "$C_RESET" "$INSTALL_DIR"
  printf "%b持久化数据  ：%b%s\n" "$C_DIM" "$C_RESET" "$data_dir"
}

cmd_update() {
  detect_os_arch
  info "开始更新 Agent Runner..."

  check_docker "false"
  prepare_files_and_dirs "true"
  install_cli_binary "true"
  pull_image

  ok "Agent Runner 更新完成。"
}

cmd_uninstall() {
  info "开始卸载 Agent Runner..."

  local data_dir image
  data_dir="$(load_env_var AGENT_DATA_DIR "$DEFAULT_DATA_DIR")"
  image="$(load_env_var AGENT_IMAGE "${IMAGE_REPO}:latest")"

  if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    local remove_vols=false
    if [ "$PURGE_MODE" = "true" ]; then
      remove_vols=true
    elif [ "$ASSUME_YES" = "false" ] && confirm "是否同时删除依赖缓存卷（Go/Cargo/npm/pnpm/Bun/uv/Playwright 缓存）？[y/N]" "N"; then
      remove_vols=true
    fi

    # 1. 先清理 Compose 管理的容器与网络
    if [ -f "${INSTALL_DIR}/docker-compose.yml" ]; then
      if [ "$remove_vols" = "true" ]; then
        compose_exec down -v --remove-orphans >/dev/null 2>&1 || true
      else
        compose_exec down --remove-orphans >/dev/null 2>&1 || true
      fi
    fi

    # 2. 兜底清理残留的 oneoff/异常退出容器与默认网络（即便 docker-compose.yml 已被删除也能清干净）
    local leftover_ctrs leftover_nets
    leftover_ctrs="$(docker ps -aq --filter "label=com.docker.compose.project=${COMPOSE_PROJECT}" 2>/dev/null || true)"
    if [ -n "$leftover_ctrs" ]; then
      # shellcheck disable=SC2086
      docker rm -f $leftover_ctrs >/dev/null 2>&1 || true
    fi
    leftover_nets="$(docker network ls -q --filter "label=com.docker.compose.project=${COMPOSE_PROJECT}" 2>/dev/null || true)"
    if [ -n "$leftover_nets" ]; then
      # shellcheck disable=SC2086
      docker network rm $leftover_nets >/dev/null 2>&1 || true
    fi

    # 3. 兜底清理关联缓存卷（避免 docker-compose.yml 不存在时遗漏）
    if [ "$remove_vols" = "true" ]; then
      local leftover_vols
      leftover_vols="$(docker volume ls -q --filter "label=com.docker.compose.project=${COMPOSE_PROJECT}" 2>/dev/null || true)"
      if [ -n "$leftover_vols" ]; then
        # shellcheck disable=SC2086
        docker volume rm -f $leftover_vols >/dev/null 2>&1 || true
      fi
      ok "已移除容器、网络及全部缓存卷。"
    else
      ok "已移除容器及网络（已保留缓存卷）。"
    fi

    # 4. 清理本地镜像（按 Image ID 清理，覆盖 <none> 悬空旧镜像与自定义 AGENT_IMAGE）
    local remove_imgs=false
    if [ "$PURGE_MODE" = "true" ]; then
      remove_imgs=true
    elif [ "$ASSUME_YES" = "false" ] && confirm "是否删除本地 Docker 镜像（${IMAGE_REPO}:*）？[y/N]" "N"; then
      remove_imgs=true
    fi

    if [ "$remove_imgs" = "true" ]; then
      local img_ids=""
      img_ids="$(docker images -q "$IMAGE_REPO" 2>/dev/null | sort -u || true)"
      if [ -n "$image" ] && [ "${image%%:*}" != "$IMAGE_REPO" ]; then
        local custom_id
        custom_id="$(docker images -q "$image" 2>/dev/null || true)"
        if [ -n "$custom_id" ]; then
          img_ids="$(printf '%s\n%s\n' "$img_ids" "$custom_id" | sed '/^$/d' | sort -u)"
        fi
      fi
      if [ -n "$img_ids" ]; then
        # shellcheck disable=SC2086
        docker rmi -f $img_ids >/dev/null 2>&1 || true
        ok "已删除本地镜像（含历史未打标旧版本）。"
      else
        info "未发现本地 Agent Runner 镜像。"
      fi
    fi
  else
    warn "未检测到可用 Docker 服务，已跳过容器/卷/镜像清理。"
  fi

  # 5. 删除全局命令链接
  if [ -L "/usr/local/bin/agent-runner" ] || [ -f "/usr/local/bin/agent-runner" ]; then
    remove_path_safe "/usr/local/bin/agent-runner" || warn "无法删除 /usr/local/bin/agent-runner，请手动移除。"
    ok "已移除 /usr/local/bin/agent-runner"
  fi
  if [ -L "${HOME}/.local/bin/agent-runner" ] || [ -f "${HOME}/.local/bin/agent-runner" ]; then
    remove_path_safe "${HOME}/.local/bin/agent-runner" || warn "无法删除 ${HOME}/.local/bin/agent-runner，请手动移除。"
    ok "已移除 ${HOME}/.local/bin/agent-runner"
  fi

  # 6. 处理持久化数据与统一安装目录（默认 data 目录位于 INSTALL_DIR/data 下）
  local data_exists=false
  local remove_data=false
  local data_inside_install=false
  if [ -d "$data_dir" ]; then
    data_exists=true
    if is_subpath_or_same "$data_dir" "$INSTALL_DIR"; then
      data_inside_install=true
    fi
    if [ "$PURGE_MODE" = "true" ] && [ "$ASSUME_YES" = "true" ]; then
      remove_data=true
    elif [ "$ASSUME_YES" = "false" ] && confirm "是否删除 Agent 持久化数据目录 ${data_dir}（含 Codex 配置与登录态）？[y/N]" "N"; then
      remove_data=true
    fi
  fi

  if [ "$data_inside_install" = "true" ] && [ "$remove_data" = "false" ]; then
    local managed_file
    for managed_file in agent-runner.sh docker-compose.yml .env .env.example codex-config.toml.example; do
      remove_path_safe "${INSTALL_DIR}/${managed_file}"
    done
    ok "已移除脚本与配置文件，仅保留持久化数据目录：${data_dir}"
    info "如需彻底删除整个目录，可执行：sudo rm -rf \"${INSTALL_DIR}\" 或使用 uninstall --purge -y"
  else
    if [ -d "$INSTALL_DIR" ]; then
      remove_path_safe "$INSTALL_DIR"
      ok "已彻底移除安装目录：${INSTALL_DIR}"
    fi
    if [ "$data_exists" = "true" ] && [ "$data_inside_install" = "false" ]; then
      if [ "$remove_data" = "true" ]; then
        remove_path_safe "$data_dir"
        ok "已删除数据目录：${data_dir}"
      else
        info "已保留数据目录：${data_dir}（如需彻底删除请手动执行 rm -rf \"${data_dir}\" 或使用 uninstall --purge -y）"
      fi
    fi
  fi

  # 7. 卸载结果自检汇总
  local remaining=0
  if [ "$data_inside_install" = "true" ] && [ "$remove_data" = "false" ]; then
    local chk_file
    for chk_file in agent-runner.sh docker-compose.yml .env .env.example codex-config.toml.example; do
      if [ -e "${INSTALL_DIR}/${chk_file}" ]; then
        warn "残留程序文件：${INSTALL_DIR}/${chk_file}"
        remaining=1
      fi
    done
    [ -d "$data_dir" ] && info "当前保留的持久化数据目录：${data_dir}"
  elif [ -d "$INSTALL_DIR" ]; then
    warn "残留安装目录：${INSTALL_DIR}"
    remaining=1
  fi
  if command -v agent-runner >/dev/null 2>&1; then
    warn "PATH 中仍存在 agent-runner：$(command -v agent-runner)"
    remaining=1
  fi
  if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    local rem_ctrs rem_vols rem_imgs
    rem_ctrs="$(docker ps -aq --filter "label=com.docker.compose.project=${COMPOSE_PROJECT}" 2>/dev/null || true)"
    rem_vols="$(docker volume ls -q --filter "label=com.docker.compose.project=${COMPOSE_PROJECT}" 2>/dev/null || true)"
    rem_imgs="$(docker images -q "$IMAGE_REPO" 2>/dev/null || true)"
    [ -n "$rem_ctrs" ] && warn "仍有残留容器：$(printf '%s' "$rem_ctrs" | tr '\n' ' ')" && remaining=1
    [ -n "$rem_vols" ] && info "当前保留的缓存卷：$(printf '%s' "$rem_vols" | tr '\n' ' ')"
    [ -n "$rem_imgs" ] && info "当前保留的本地镜像 ID：$(printf '%s' "$rem_imgs" | tr '\n' ' ')"
  fi

  if [ "$remaining" -eq 0 ]; then
    ok "Agent Runner 卸载完成且无异常残留（未改动宿主机 ~/.gitconfig、~/.git-credentials 和 ~/.config/gh）。"
  else
    warn "卸载已完成，但存在上述残留项，请按提示确认处理。"
  fi
}

cmd_doctor() {
  detect_os_arch
  printf "=== Agent Runner 环境诊断 ===\n"
  info "系统平台：${OS_NAME} / ${ARCH_NORM}"

  check_docker "false" || true
  check_git_and_gh "false" || true
  check_codex_status || true

  if [ -f "${INSTALL_DIR}/docker-compose.yml" ] && [ -f "${INSTALL_DIR}/.env" ]; then
    local image data_dir
    image="$(load_env_var AGENT_IMAGE "${IMAGE_REPO}:latest")"
    data_dir="$(load_env_var AGENT_DATA_DIR "$DEFAULT_DATA_DIR")"
    ok "安装目录：${INSTALL_DIR}"
    info "当前镜像：${image}"
    info "数据目录：${data_dir}"
    if command -v docker >/dev/null 2>&1 && docker image inspect "$image" >/dev/null 2>&1; then
      ok "本地已存在镜像：${image}"
    else
      warn "本地尚未拉取镜像：${image}（可执行 agent-runner update 拉取）"
    fi
  else
    warn "尚未完成安装（缺少 ${INSTALL_DIR}/docker-compose.yml 或 .env），请先运行 install。"
  fi
}

cmd_run_service() {
  local service="$1"
  shift || true

  if [ ! -f "${INSTALL_DIR}/docker-compose.yml" ]; then
    err "未检测到安装配置：${INSTALL_DIR}/docker-compose.yml，请先运行：agent-runner install"
    return 1
  fi
  if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
    err "Docker 未安装或未运行，请先执行 agent-runner doctor 排查。"
    return 1
  fi

  if [ -t 0 ]; then
    WORKSPACE_DIR="${WORKSPACE_DIR:-$PWD}" compose_exec run --rm "$service" "$@"
  elif can_open_tty; then
    WORKSPACE_DIR="${WORKSPACE_DIR:-$PWD}" compose_exec run --rm "$service" "$@" < /dev/tty
  else
    WORKSPACE_DIR="${WORKSPACE_DIR:-$PWD}" compose_exec run --rm -T "$service" "$@"
  fi
}

cmd_config() {
  local env_file="${INSTALL_DIR}/.env"
  if [ ! -f "$env_file" ]; then
    warn "尚未找到配置文件：${env_file}，请先执行安装。"
    return 1
  fi

  local editor="${EDITOR:-}"
  if [ -z "$editor" ]; then
    if command -v nano >/dev/null 2>&1; then
      editor="nano"
    elif command -v vi >/dev/null 2>&1; then
      editor="vi"
    fi
  fi

  if [ -n "$editor" ] && has_tty; then
    info "使用 ${editor} 编辑配置：${env_file}"
    if [ -t 0 ]; then
      "$editor" "$env_file"
    else
      "$editor" "$env_file" < /dev/tty > /dev/tty
    fi
  else
    info "配置文件路径：${env_file}"
    cat "$env_file"
  fi
}

# ---------- Codex 自定义 API / 模型 / 密钥配置 ----------
codex_config_path() {
  local data_dir
  data_dir="$(load_env_var AGENT_DATA_DIR "$DEFAULT_DATA_DIR")"
  printf '%s/codex/config.toml' "$data_dir"
}

check_codex_status() {
  local data_dir cfg auth_file
  data_dir="$(load_env_var AGENT_DATA_DIR "$DEFAULT_DATA_DIR")"
  cfg="${data_dir}/codex/config.toml"
  auth_file="${data_dir}/codex/auth.json"

  if [ -f "$cfg" ]; then
    local provider model base_url env_key key_val
    provider="$(read_toml_val "$cfg" "model_provider")"
    model="$(read_toml_val "$cfg" "model")"
    base_url="$(read_toml_val "$cfg" "base_url")"
    env_key="$(read_toml_val "$cfg" "env_key")"
    env_key="${env_key:-CODEX_API_KEY}"
    key_val="$(load_env_var "$env_key" "")"

    ok "Codex 配置文件存在：${cfg}"
    info "Codex Provider=${provider:-default} | Model=${model:-默认} | BaseURL=${base_url:-默认}"
    if [ -n "$key_val" ]; then
      ok "Codex 密钥已配置（${env_key}=$(mask_secret "$key_val")）"
    elif [ -f "$auth_file" ]; then
      ok "检测到 Codex 认证文件：${auth_file}"
    else
      warn "未在 ${INSTALL_DIR}/.env 中检测到 ${env_key}，请运行 agent-runner codex-config 设置密钥。"
    fi
  elif [ -f "$auth_file" ]; then
    ok "Codex 使用官方默认配置，已检测到登录凭据：${auth_file}"
  else
    local openai_key
    openai_key="$(load_env_var OPENAI_API_KEY "")"
    if [ -n "$openai_key" ]; then
      ok "Codex 将使用 .env 中的 OPENAI_API_KEY（$(mask_secret "$openai_key")）"
    else
      info "Codex 尚未配置自定义接口（可运行 agent-runner codex-config 配置，或执行 agent-runner codex login 登录官方账号）。"
    fi
  fi
}

show_codex_config() {
  local cfg env_key key_val
  cfg="$(codex_config_path)"
  printf "=== 当前 Codex 配置 ===\n"
  info "配置文件：${cfg}"
  if [ -f "$cfg" ]; then
    env_key="$(read_toml_val "$cfg" "env_key")"
    env_key="${env_key:-CODEX_API_KEY}"
    key_val="$(load_env_var "$env_key" "")"
    info "密钥状态：${env_key}=$(mask_secret "$key_val")"
    printf -- "----------------------------------------\n"
    cat "$cfg"
    printf -- "----------------------------------------\n"
  else
    info "当前未启用自定义 config.toml（使用官方默认接口）。"
    key_val="$(load_env_var CODEX_API_KEY "")"
    info "CODEX_API_KEY=$(mask_secret "$key_val")"
  fi
}

edit_codex_config_file() {
  local cfg data_dir
  data_dir="$(load_env_var AGENT_DATA_DIR "$DEFAULT_DATA_DIR")"
  cfg="${data_dir}/codex/config.toml"
  ensure_dir_writable "${data_dir}/codex"

  if [ ! -f "$cfg" ]; then
    if [ -f "${INSTALL_DIR}/codex-config.toml.example" ]; then
      cp "${INSTALL_DIR}/codex-config.toml.example" "$cfg"
      info "已从模板初始化：${cfg}"
    else
      touch "$cfg"
    fi
  fi

  local editor="${EDITOR:-}"
  if [ -z "$editor" ]; then
    if command -v nano >/dev/null 2>&1; then
      editor="nano"
    elif command -v vi >/dev/null 2>&1; then
      editor="vi"
    fi
  fi

  if [ -n "$editor" ] && has_tty; then
    info "使用 ${editor} 编辑：${cfg}"
    if [ -t 0 ]; then
      "$editor" "$cfg"
    else
      "$editor" "$cfg" < /dev/tty > /dev/tty
    fi
  else
    info "配置文件路径：${cfg}"
    cat "$cfg"
  fi
}

reset_codex_config() {
  local cfg
  cfg="$(codex_config_path)"
  if [ -f "$cfg" ]; then
    local bak="${cfg}.bak.$(date +%Y%m%d%H%M%S)"
    mv -f "$cfg" "$bak"
    ok "已备份并移除自定义配置：${bak}"
    info "Codex 已恢复为官方默认接口（可执行 agent-runner codex login 登录官方账号）。"
  else
    info "当前已是官方默认配置（不存在 ${cfg}）。"
  fi
}

write_codex_custom_config() {
  local provider="$1"
  local base_url="$2"
  local model="$3"
  local reasoning="$4"
  local env_key="$5"
  local api_key="$6"

  if ! printf '%s' "$provider" | grep -qE '^[a-zA-Z0-9_-]+$'; then
    err "Provider 名称仅允许字母、数字、下划线和短横线：${provider}"
    return 1
  fi
  if [ -z "$base_url" ]; then
    err "必须提供自定义 API 接口地址（--base-url），例如：https://api.example.com/v1"
    return 1
  fi
  case "$base_url" in
    http://*|https://*) ;;
    *) warn "接口地址未以 http:// 或 https:// 开头：${base_url}" ;;
  esac

  local data_dir cfg
  data_dir="$(load_env_var AGENT_DATA_DIR "$DEFAULT_DATA_DIR")"
  cfg="${data_dir}/codex/config.toml"
  ensure_dir_writable "$INSTALL_DIR"
  ensure_dir_writable "${data_dir}/codex"

  if [ -f "$cfg" ]; then
    cp -f "$cfg" "${cfg}.bak"
  fi

  local esc_provider esc_model esc_reasoning esc_url esc_env_key
  esc_provider="$(toml_escape "$provider")"
  esc_model="$(toml_escape "$model")"
  esc_reasoning="$(toml_escape "$reasoning")"
  esc_url="$(toml_escape "$base_url")"
  esc_env_key="$(toml_escape "$env_key")"

  cat > "$cfg" <<EOF
# 由 agent-runner codex-config 自动生成
model_provider = "${esc_provider}"
model = "${esc_model}"
model_reasoning_effort = "${esc_reasoning}"

[model_providers.${provider}]
name = "${esc_provider}"
base_url = "${esc_url}"
wire_api = "responses"
env_key = "${esc_env_key}"
requires_openai_auth = false
stream_idle_timeout_ms = 300000

[projects."/workspace"]
trust_level = "trusted"

[notice]
hide_rate_limit_model_nudge = true
EOF
  ok "已写入 Codex 配置：${cfg}"

  if [ -n "$api_key" ]; then
    if [ ! -f "${INSTALL_DIR}/.env" ]; then
      touch "${INSTALL_DIR}/.env"
    fi
    set_env_var "$env_key" "$api_key"
    chmod 600 "${INSTALL_DIR}/.env" 2>/dev/null || true
    ok "已将密钥写入 ${INSTALL_DIR}/.env（${env_key}=$(mask_secret "$api_key")，权限 600）"
  else
    local existing_key
    existing_key="$(load_env_var "$env_key" "")"
    if [ -n "$existing_key" ]; then
      info "已保留现有密钥：${env_key}=$(mask_secret "$existing_key")"
    else
      warn "未设置密钥 ${env_key}，请通过 --api-key 或编辑 ${INSTALL_DIR}/.env 补充。"
    fi
  fi

  printf "\n"
  info "生效配置：provider=${provider} | model=${model} | reasoning=${reasoning} | base_url=${base_url}"
}

interactive_codex_setup() {
  local cfg cur_provider cur_url cur_model cur_reasoning cur_env_key cur_key
  cfg="$(codex_config_path)"
  cur_provider="$(read_toml_val "$cfg" "model_provider")"
  cur_url="$(read_toml_val "$cfg" "base_url")"
  cur_model="$(read_toml_val "$cfg" "model")"
  cur_reasoning="$(read_toml_val "$cfg" "model_reasoning_effort")"
  cur_env_key="$(read_toml_val "$cfg" "env_key")"

  cur_provider="${cur_provider:-custom}"
  cur_model="${cur_model:-gpt-6.2-sol}"
  cur_reasoning="${cur_reasoning:-high}"
  cur_env_key="${cur_env_key:-CODEX_API_KEY}"
  cur_key="$(load_env_var "$cur_env_key" "")"

  printf "=== 配置 Codex 自定义 API 接口 / 模型 / 密钥 ===\n"
  info "直接回车可保留括号内的默认值。\n"

  local in_url="" in_model="" in_reasoning="" in_provider="" in_key=""
  read_input "API Base URL（远程或 http://host.docker.internal:8080/v1）[当前: ${cur_url:-无}]: " in_url || return 1
  in_url="${in_url:-$cur_url}"
  if [ -z "$in_url" ]; then
    err "API Base URL 不能为空。"
    return 1
  fi

  read_input "默认模型 Model [当前: ${cur_model}]: " in_model || return 1
  in_model="${in_model:-$cur_model}"

  read_input "推理强度（low/medium/high/xhigh/max）[当前: ${cur_reasoning}]: " in_reasoning || return 1
  in_reasoning="${in_reasoning:-$cur_reasoning}"

  read_input "Provider 标识名 [当前: ${cur_provider}]: " in_provider || return 1
  in_provider="${in_provider:-$cur_provider}"

  read_secret "API Key（输入隐藏，留空保留现有 $(mask_secret "$cur_key")）: " in_key || return 1

  write_codex_custom_config "$in_provider" "$in_url" "$in_model" "$in_reasoning" "$cur_env_key" "$in_key"
}

cmd_codex_config() {
  local action=""
  local opt_url="" opt_model="" opt_key="" opt_reasoning="" opt_provider="" opt_env_key=""

  while [ $# -gt 0 ]; do
    case "$1" in
      --base-url)   opt_url="${2:-}"; shift 2 ;;
      --model)      opt_model="${2:-}"; shift 2 ;;
      --api-key)    opt_key="${2:-}"; shift 2 ;;
      --reasoning)  opt_reasoning="${2:-}"; shift 2 ;;
      --provider)   opt_provider="${2:-}"; shift 2 ;;
      --env-key)    opt_env_key="${2:-}"; shift 2 ;;
      --show)       action="show"; shift ;;
      --edit)       action="edit"; shift ;;
      --reset)      action="reset"; shift ;;
      -h|--help)
        cat <<'EOF'
用法：
  agent-runner codex-config                                   # 交互式配置菜单
  agent-runner codex-config --base-url <URL> [选项]           # 命令行一键写入自定义接口
  agent-runner codex-config --show                            # 查看当前配置（密钥脱敏）
  agent-runner codex-config --edit                            # 使用编辑器修改 config.toml
  agent-runner codex-config --reset                           # 备份并重置为官方默认接口

选项：
  --base-url <URL>          自定义 API 接口地址（通常以 /v1 结尾）
  --model <MODEL>           默认模型名称（默认：gpt-6.2-sol）
  --api-key <KEY>           API 密钥（安全写入 /opt/agent-runner/.env）
  --reasoning <LEVEL>       推理强度：low / medium / high / xhigh / max（默认：high）
  --provider <NAME>         Provider 标识名（默认：custom）
  --env-key <ENV_VAR>       密钥环境变量名（默认：CODEX_API_KEY）
EOF
        return 0
        ;;
      *)
        err "codex-config 未知参数：$1"
        return 1
        ;;
    esac
  done

  if [ "$action" = "show" ]; then
    show_codex_config
    return $?
  elif [ "$action" = "edit" ]; then
    edit_codex_config_file
    return $?
  elif [ "$action" = "reset" ]; then
    reset_codex_config
    return $?
  fi

  # 若传入了任意配置参数，直接非交互写入
  if [ -n "$opt_url" ] || [ -n "$opt_model" ] || [ -n "$opt_key" ] || [ -n "$opt_reasoning" ] || [ -n "$opt_provider" ] || [ -n "$opt_env_key" ]; then
    local cfg cur_provider cur_url cur_model cur_reasoning cur_env_key
    cfg="$(codex_config_path)"
    cur_provider="$(read_toml_val "$cfg" "model_provider")"
    cur_url="$(read_toml_val "$cfg" "base_url")"
    cur_model="$(read_toml_val "$cfg" "model")"
    cur_reasoning="$(read_toml_val "$cfg" "model_reasoning_effort")"
    cur_env_key="$(read_toml_val "$cfg" "env_key")"

    write_codex_custom_config \
      "${opt_provider:-${cur_provider:-custom}}" \
      "${opt_url:-$cur_url}" \
      "${opt_model:-${cur_model:-gpt-6.2-sol}}" \
      "${opt_reasoning:-${cur_reasoning:-high}}" \
      "${opt_env_key:-${cur_env_key:-CODEX_API_KEY}}" \
      "$opt_key"
    return $?
  fi

  # 交互式子菜单
  if ! has_tty; then
    err "非交互环境请通过参数指定配置，运行 agent-runner codex-config --help 查看示例。"
    return 1
  fi

  printf "%b--- Codex 自定义接口与密钥管理 ---%b\n" "$C_BLUE" "$C_RESET"
  printf "  1) 配置 / 更新自定义 API 接口、模型与密钥\n"
  printf "  2) 查看当前 Codex 配置（密钥脱敏）\n"
  printf "  3) 手动编辑 config.toml\n"
  printf "  4) 重置为官方默认（移除自定义接口）\n"
  printf "  0) 返回\n"

  local sub=""
  if ! read_input "请选择操作 [0-4]: " sub; then
    return 0
  fi
  printf "\n"
  case "$sub" in
    1) interactive_codex_setup ;;
    2) show_codex_config ;;
    3) edit_codex_config_file ;;
    4) reset_codex_config ;;
    0|q|Q|"") return 0 ;;
    *) warn "无效选项：${sub}" ;;
  esac
}

cmd_menu() {
  while true; do
    local status_text="未安装"
    if [ -f "${INSTALL_DIR}/docker-compose.yml" ] && [ -f "${INSTALL_DIR}/.env" ]; then
      local cur_image
      cur_image="$(load_env_var AGENT_IMAGE "${IMAGE_REPO}:latest")"
      status_text="已安装（镜像：${cur_image}）"
    fi

    printf "\n%b========================================%b\n" "$C_BLUE" "$C_RESET"
    printf "%b        Agent Runner 管理菜单           %b\n" "$C_BLUE" "$C_RESET"
    printf "%b========================================%b\n" "$C_BLUE" "$C_RESET"
    printf "  当前状态：%s\n" "$status_text"
    printf "  安装目录：%s\n" "$INSTALL_DIR"
    printf "  当前目录：%s\n" "$PWD"
    printf "%b----------------------------------------%b\n" "$C_DIM" "$C_RESET"
    printf "  1) 安装 Agent Runner（全量版 :latest）\n"
    printf "  2) 配置 Codex 自定义 API / 模型 / 密钥\n"
    printf "  3) 更新脚本配置与最新镜像\n"
    printf "  4) 环境诊断（Docker / gh / Git / Codex）\n"
    printf "  5) 启动 OpenAI Codex CLI（当前目录）\n"
    printf "  6) 启动 Antigravity CLI（当前目录）\n"
    printf "  7) 进入容器 Bash 终端（当前目录）\n"
    printf "  8) 查看 / 编辑基础配置（.env）\n"
    printf "  9) 卸载 Agent Runner\n"
    printf "  0) 退出\n"
    printf "%b----------------------------------------%b\n" "$C_DIM" "$C_RESET"

    local choice=""
    if ! read_input "请输入选项 [0-9]: " choice; then
      printf "\n"
      info "输入已结束，退出菜单。"
      break
    fi
    printf "\n"

    case "$choice" in
      1)
        cmd_install || true
        pause_menu
        ;;
      2)
        cmd_codex_config || true
        pause_menu
        ;;
      3)
        cmd_update || true
        pause_menu
        ;;
      4)
        cmd_doctor || true
        pause_menu
        ;;
      5)
        cmd_run_service "codex" || true
        break
        ;;
      6)
        cmd_run_service "agy" || true
        break
        ;;
      7)
        cmd_run_service "shell" || true
        break
        ;;
      8)
        cmd_config || true
        pause_menu
        ;;
      9)
        PURGE_MODE=false
        cmd_uninstall || true
        pause_menu
        ;;
      0|q|Q)
        info "已退出。"
        break
        ;;
      "")
        ;;
      *)
        warn "无效选项：${choice}，请输入 0-9。"
        ;;
    esac
  done
}

usage() {
  cat <<'EOF'
Agent Runner 管理与运行工具

用法：
  agent-runner [命令] [选项]       # 不带参数时打开交互式管理菜单

命令：
  menu                           打开交互式管理菜单
  install [-y]                   检测环境、拉取全量版镜像并安装 CLI（统一存放于 /opt/agent-runner）
  update                         更新脚本配置并拉取最新镜像
  uninstall [--purge] [-y]       卸载 CLI 与配置（--purge -y 同时清理缓存卷、镜像与数据目录）
  doctor                         诊断 Docker、Compose、gh 登录态、Git 与 Codex 配置
  codex-config [选项]            配置 Codex 自定义 API 接口、模型与密钥（--help 查看详情）
  config                         查看或编辑基础配置文件（/opt/agent-runner/.env）
  codex [args...]                在当前目录启动 OpenAI Codex CLI 容器
  agy   [args...]                在当前目录启动 Antigravity CLI 容器
  shell [args...]                在当前目录进入交互式 Bash 容器
  help                           显示本帮助信息

选项：
  --purge                        卸载时一并清理缓存卷与本地镜像（配合 -y 同时删除 data 目录）
  --local                        优先使用当前本地仓库文件而非远程下载
  -y, --yes                      跳过交互确认（适合自动化脚本）
EOF
}

main() {
  local cmd=""

  if [ $# -gt 0 ]; then
    case "$1" in
      menu|install|update|uninstall|doctor|codex-config|config|codex|agy|shell|help|-h|--help)
        cmd="$1"
        shift
        ;;
    esac
  fi

  # codex / agy / shell / codex-config 直接透传后续全部参数
  if [ "$cmd" = "codex" ] || [ "$cmd" = "agy" ] || [ "$cmd" = "shell" ]; then
    cmd_run_service "$cmd" "$@"
    return $?
  fi
  if [ "$cmd" = "codex-config" ]; then
    cmd_codex_config "$@"
    return $?
  fi

  while [ $# -gt 0 ]; do
    case "$1" in
      --purge) PURGE_MODE=true ;;
      --local) USE_LOCAL=true ;;
      -y|--yes) ASSUME_YES=true ;;
      -h|--help) cmd="help" ;;
      *)
        err "未知参数：$1"
        usage
        return 1
        ;;
    esac
    shift
  done

  # 未指定子命令时：若处于交互终端且未指定直接安装参数，打开交互式菜单；否则默认执行安装
  if [ -z "$cmd" ]; then
    if [ "$ASSUME_YES" = "false" ] && has_tty; then
      cmd="menu"
    else
      cmd="install"
    fi
  fi

  case "$cmd" in
    menu)      cmd_menu ;;
    install)   cmd_install ;;
    update)    cmd_update ;;
    uninstall) cmd_uninstall ;;
    doctor)    cmd_doctor ;;
    config)    cmd_config ;;
    help|-h|--help) usage ;;
  esac
}

main "$@"
