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

INSTALL_DIR="${AGENT_RUNNER_HOME:-${HOME}/.agent-runner}"
DEFAULT_DATA_DIR="${AGENT_DATA_DIR:-${HOME}/agent-docker}"
IMAGE_REPO="${AGENT_RUNNER_IMAGE_REPO:-ghcr.io/${REPO_OWNER}/${REPO_NAME}}"
COMPOSE_PROJECT="agent-runner"

ASSUME_YES=false
IMAGE_VARIANT=""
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

  mkdir -p "$INSTALL_DIR"
  fetch_asset "docker-compose.yml" "${INSTALL_DIR}/docker-compose.yml" "$prefer_remote"
  fetch_asset ".env.example" "${INSTALL_DIR}/.env.example" "$prefer_remote"

  # 计算镜像标签
  local target_image=""
  case "$IMAGE_VARIANT" in
    slim) target_image="${IMAGE_REPO}:slim" ;;
    full) target_image="${IMAGE_REPO}:latest" ;;
    "")   target_image="" ;;
  esac

  if [ ! -f "${INSTALL_DIR}/.env" ]; then
    cp "${INSTALL_DIR}/.env.example" "${INSTALL_DIR}/.env"
    set_env_var "HOST_HOME" "$HOME"
    set_env_var "AGENT_DATA_DIR" "$DEFAULT_DATA_DIR"
    set_env_var "AGENT_IMAGE" "${target_image:-${IMAGE_REPO}:latest}"
    ok "已生成配置文件：${INSTALL_DIR}/.env"
  elif [ -n "$target_image" ]; then
    set_env_var "AGENT_IMAGE" "$target_image"
    ok "已更新镜像配置：AGENT_IMAGE=${target_image}"
  else
    ok "已保留现有配置文件：${INSTALL_DIR}/.env"
  fi

  local host_home data_dir
  host_home="$(load_env_var HOST_HOME "$HOME")"
  data_dir="$(load_env_var AGENT_DATA_DIR "$DEFAULT_DATA_DIR")"

  mkdir -p "${data_dir}/codex" "${data_dir}/gemini" "${host_home}/.config/gh"
  ok "持久化目录就绪：${data_dir}/{codex,gemini}"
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

  printf "\n%b安装完成！现在可在任意项目目录直接运行：%b\n" "$C_GREEN" "$C_RESET"
  printf "  agent-runner codex          # 启动 OpenAI Codex CLI\n"
  printf "  agent-runner agy            # 启动 Antigravity CLI\n"
  printf "  agent-runner shell          # 进入容器 Bash 终端\n"
  printf "  agent-runner doctor         # 检查运行环境与登录状态\n"
  printf "  agent-runner update         # 更新脚本与最新镜像\n"
  printf "  agent-runner uninstall      # 卸载 Agent Runner\n"
  printf "\n%b配置文件路径：%b%s/.env\n" "$C_DIM" "$C_RESET" "$INSTALL_DIR"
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

  if [ -f "${INSTALL_DIR}/docker-compose.yml" ] && command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    local remove_vols=false
    if [ "$PURGE_MODE" = "true" ]; then
      remove_vols=true
    elif [ "$ASSUME_YES" = "false" ] && confirm "是否同时删除依赖缓存卷（Go/Cargo/npm/Bun/uv 缓存）？[y/N]" "N"; then
      remove_vols=true
    fi

    if [ "$remove_vols" = "true" ]; then
      compose_exec down -v --remove-orphans >/dev/null 2>&1 || true
      ok "已移除容器及缓存卷。"
    else
      compose_exec down --remove-orphans >/dev/null 2>&1 || true
      ok "已移除容器（已保留缓存卷）。"
    fi

    local remove_imgs=false
    if [ "$PURGE_MODE" = "true" ]; then
      remove_imgs=true
    elif [ "$ASSUME_YES" = "false" ] && confirm "是否删除本地 Docker 镜像（${IMAGE_REPO}:*）？[y/N]" "N"; then
      remove_imgs=true
    fi

    if [ "$remove_imgs" = "true" ]; then
      local imgs
      imgs="$(docker images --format '{{.Repository}}:{{.Tag}}' "$IMAGE_REPO" 2>/dev/null || true)"
      if [ -n "$imgs" ]; then
        # shellcheck disable=SC2086
        docker rmi $imgs >/dev/null 2>&1 || true
        ok "已删除本地镜像。"
      fi
    fi
  fi

  # 删除命令链接
  if [ -L "/usr/local/bin/agent-runner" ] || [ -f "/usr/local/bin/agent-runner" ]; then
    if [ -w "/usr/local/bin" ]; then
      rm -f "/usr/local/bin/agent-runner"
    else
      run_as_root rm -f "/usr/local/bin/agent-runner" || warn "无法删除 /usr/local/bin/agent-runner，请手动移除。"
    fi
    ok "已移除 /usr/local/bin/agent-runner"
  fi
  if [ -L "${HOME}/.local/bin/agent-runner" ] || [ -f "${HOME}/.local/bin/agent-runner" ]; then
    rm -f "${HOME}/.local/bin/agent-runner"
    ok "已移除 ${HOME}/.local/bin/agent-runner"
  fi

  # 删除安装配置目录
  if [ -d "$INSTALL_DIR" ]; then
    rm -rf "$INSTALL_DIR"
    ok "已移除安装目录：${INSTALL_DIR}"
  fi

  # 持久化登录数据默认保留，仅在 --purge 或交互明确确认时删除
  if [ -d "$data_dir" ]; then
    local remove_data=false
    if [ "$PURGE_MODE" = "true" ] && [ "$ASSUME_YES" = "true" ]; then
      remove_data=true
    elif [ "$ASSUME_YES" = "false" ] && confirm "是否删除 Agent 持久化登录数据目录 ${data_dir}（删除后需重新登录 codex/agy）？[y/N]" "N"; then
      remove_data=true
    fi

    if [ "$remove_data" = "true" ]; then
      rm -rf "$data_dir"
      ok "已删除数据目录：${data_dir}"
    else
      info "已保留数据目录：${data_dir}"
    fi
  fi

  ok "Agent Runner 卸载完成（未改动宿主机 ~/.gitconfig、~/.git-credentials 和 ~/.config/gh）。"
}

cmd_doctor() {
  detect_os_arch
  printf "=== Agent Runner 环境诊断 ===\n"
  info "系统平台：${OS_NAME} / ${ARCH_NORM}"

  check_docker "false" || true
  check_git_and_gh "false" || true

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
    printf "  当前目录：%s\n" "$PWD"
    printf "%b----------------------------------------%b\n" "$C_DIM" "$C_RESET"
    printf "  1) 安装 Agent Runner（全栈版 :latest）\n"
    printf "  2) 安装 Agent Runner（极简版 :slim）\n"
    printf "  3) 更新脚本配置与最新镜像\n"
    printf "  4) 环境诊断（Docker / gh / Git）\n"
    printf "  5) 启动 OpenAI Codex CLI（当前目录）\n"
    printf "  6) 启动 Antigravity CLI（当前目录）\n"
    printf "  7) 进入容器 Bash 终端（当前目录）\n"
    printf "  8) 查看 / 编辑配置（.env）\n"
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
        IMAGE_VARIANT="full"
        cmd_install || true
        pause_menu
        ;;
      2)
        IMAGE_VARIANT="slim"
        cmd_install || true
        pause_menu
        ;;
      3)
        IMAGE_VARIANT=""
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
  install [--slim|--full] [-y]   检测环境、拉取镜像并安装 CLI（默认全栈版 :latest）
  update  [--slim|--full]        更新脚本配置并拉取最新镜像
  uninstall [--purge] [-y]       卸载 CLI 与配置（--purge 同时清理缓存卷与镜像）
  doctor                         诊断 Docker、Compose、gh 登录态与 Git 凭据
  config                         查看或编辑配置文件（~/.agent-runner/.env）
  codex [args...]                在当前目录启动 OpenAI Codex CLI 容器
  agy   [args...]                在当前目录启动 Antigravity CLI 容器
  shell [args...]                在当前目录进入交互式 Bash 容器
  help                           显示本帮助信息

选项：
  --slim                         使用极简版镜像（:slim）
  --full                         使用全栈版镜像（:latest）
  --purge                        卸载时一并清理缓存卷与本地镜像
  --local                        优先使用当前本地仓库文件而非远程下载
  -y, --yes                      跳过交互确认（适合自动化脚本）
EOF
}

main() {
  local cmd=""

  if [ $# -gt 0 ]; then
    case "$1" in
      menu|install|update|uninstall|doctor|config|codex|agy|shell|help|-h|--help)
        cmd="$1"
        shift
        ;;
    esac
  fi

  # codex / agy / shell 直接透传后续全部参数给容器内命令
  if [ "$cmd" = "codex" ] || [ "$cmd" = "agy" ] || [ "$cmd" = "shell" ]; then
    cmd_run_service "$cmd" "$@"
    return $?
  fi

  while [ $# -gt 0 ]; do
    case "$1" in
      --slim)  IMAGE_VARIANT="slim" ;;
      --full)  IMAGE_VARIANT="full" ;;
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
    if [ "$ASSUME_YES" = "false" ] && [ -z "$IMAGE_VARIANT" ] && has_tty; then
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
