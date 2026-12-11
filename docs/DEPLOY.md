# Agent Runner 部署与运维文档

本文档说明如何在 Linux / macOS 服务器或本地开发机上部署和运行 `agent-runner`，以及如何配置 CI/CD 自动构建。

---

## 1. 环境要求

- **Docker Engine** `>= 24.0`
- **Docker Compose** `v2.20+`（需支持 `env_file.required: false` 与 `host-gateway`）
- **系统架构**：`linux/amd64` 或 `linux/arm64`（镜像已内置双架构 Manifest，拉取时自动匹配）

验证环境：

```bash
docker --version
docker compose version
```

---

## 2. 方式一：一键脚本部署（推荐）

无需手动克隆仓库，直接运行 [install.sh](../install.sh) 即可打开交互式中文管理菜单，自动检测环境（Docker / Compose v2 / `gh` 登录态 / Git 凭据，并可自动修复误创建的空目录）、初始化挂载路径、拉取镜像并注册全局 `agent-runner` 命令：

```bash
# 打开交互式管理菜单（安装 / 更新 / 诊断 / 启动 / 卸载）
curl -fsSL https://raw.githubusercontent.com/chillln2026/agent-runner/main/install.sh | bash

# 跳过菜单直接安装全量版（:latest）
curl -fsSL https://raw.githubusercontent.com/chillln2026/agent-runner/main/install.sh | bash -s -- install

# 自动化静默安装（跳过交互提示）
curl -fsSL https://raw.githubusercontent.com/chillln2026/agent-runner/main/install.sh | bash -s -- -y
```

安装完成后，所有下载与生成的文件统一存放在 `/opt/agent-runner` 下（配置文件为 `/opt/agent-runner/.env`，持久化登录态位于 `/opt/agent-runner/data/{codex,gemini,keyrings}`），可在任意项目目录下执行：

```bash
agent-runner                      # 打开交互式管理菜单
agent-runner codex-config         # 配置 Codex 自定义 API 接口、模型与密钥
agent-runner codex                # 在当前目录启动 Codex CLI（支持透传参数）
agent-runner agy                  # 在当前目录启动 Antigravity CLI（支持透传参数）
agent-runner shell                # 进入容器 Bash
agent-runner doctor               # 体检：检测 Docker、Daemon、Compose、gh 登录态与 Codex 配置
agent-runner config               # 查看或编辑 /opt/agent-runner/.env
agent-runner update               # 更新脚本、Compose 配置并拉取最新镜像
agent-runner uninstall            # 交互式卸载（默认保留 /opt/agent-runner/data 持久化登录态）
agent-runner uninstall --purge -y # 彻底卸载（清空整个 /opt/agent-runner、缓存卷与本地镜像）
```

### 2.1 Codex 自定义 API 接口、模型与密钥配置

Codex CLI 的配置文件位于宿主机 `/opt/agent-runner/data/codex/config.toml`（容器内挂载为 `/root/.codex/config.toml`），模板参见 [codex/config.toml.example](../codex/config.toml.example)。

可通过命令一键配置（自动写入 `config.toml`，并将密钥写入 `/opt/agent-runner/.env` 的 `CODEX_API_KEY`，权限自动设为 `600`，不与官方 ChatGPT 登录态冲突）：

```bash
# 方式 A：交互式向导（也可在 agent-runner 主菜单选择选项 2）
agent-runner codex-config

# 方式 B：命令行一步完成
agent-runner codex-config \
  --base-url https://api.example.com/v1 \
  --model gpt-6.2-sol \
  --reasoning high \
  --api-key sk-your-api-key

# 查看当前配置（密钥自动脱敏）
agent-runner codex-config --show

# 手动编辑 config.toml
agent-runner codex-config --edit

# 备份并还原为官方默认接口（改用 agent-runner codex login）
agent-runner codex-config --reset
```

> **Linux 自动装 Docker 说明**：若脚本检测到宿主机未安装 Docker，会自动询问是否通过官方 `https://get.docker.com` 安装并启动服务；若检测到宿主机已安装 `gh` 但未登录，也会引导执行 `gh auth login`。

---

## 3. 方式二：手动克隆 + Docker Compose 部署

### 3.1 获取部署文件

```bash
git clone https://github.com/chillln2026/agent-runner.git
cd agent-runner
```

### 3.2 创建配置文件

```bash
cp .env.example .env
```

根据宿主机环境编辑 `.env`：
- **普通非 root 用户**：将 `HOST_HOME` 改为 `$HOME`（如 `/home/ubuntu`），并确保 `AGENT_DATA_DIR`（默认 `/opt/agent-runner/data`）对当前用户可写。
- **代理场景**：如需经由宿主机代理访问模型 API，取消注释 `HTTP_PROXY` / `HTTPS_PROXY` 并填写宿主机代理端口（容器已通过 `host.docker.internal:host-gateway` 映射宿主机）。

### 3.3 初始化宿主机挂载路径（重要）

[docker-compose.yml](../docker-compose.yml) 会挂载以下宿主机路径用于持久化登录态与 Git/GH 凭据。**在首次启动前必须先确保对应目录和文件已存在**，否则 Docker 会将不存在的文件路径自动创建为**空目录**，导致 `git` 读取配置失败：

```bash
# 加载 .env 中的路径变量（或使用默认值）
set -a && source .env && set +a
AGENT_DATA_DIR="${AGENT_DATA_DIR:-/opt/agent-runner/data}"
HOST_HOME="${HOST_HOME:-/root}"

# 1. 创建 Agent 持久化目录（codex / gemini 配置及 agy OAuth 凭据库）
mkdir -p "${AGENT_DATA_DIR}/codex" "${AGENT_DATA_DIR}/gemini" "${AGENT_DATA_DIR}/keyrings"
chmod 700 "${AGENT_DATA_DIR}/keyrings"

# 2. 创建 Git / GitHub CLI 配置占位（若尚未存在）
mkdir -p "${HOST_HOME}/.config/gh"
touch "${HOST_HOME}/.gitconfig" "${HOST_HOME}/.git-credentials"
```

> **安全提示**：
> - `.gitconfig`、`.git-credentials` 与 `.config/gh` 均以只读（`:ro`）方式挂载进容器，防止 Agent 意外改写宿主机凭据。
> - `codex` 与 `agy` 服务默认分别使用 `--sandbox danger-full-access` 和 `--dangerously-skip-permissions`，由容器层提供隔离边界。请仅挂载你授权给 Agent 操作的 `WORKSPACE_DIR`。

### 3.4 拉取镜像并运行

```bash
# 拉取最新镜像
docker compose pull

# 启动 OpenAI Codex（针对指定项目目录）
WORKSPACE_DIR=/path/to/your-project docker compose run --rm codex

# 启动 Antigravity CLI（针对指定项目目录）
WORKSPACE_DIR=/path/to/your-project docker compose run --rm agy

# 进入交互式 Bash（用于调试、查看版本或同时调用多个工具）
WORKSPACE_DIR=/path/to/your-project docker compose run --rm shell
```

若 GHCR 仓库为私有包，需先使用带有 `read:packages` 权限的 PAT 登录：

```bash
echo "$GH_PAT" | docker login ghcr.io -u <github-username> --password-stdin
```

---

## 4. 配置便捷命令（可选）

可将常用启动方式写入 `~/.bashrc` 或 `~/.zshrc`，在任意代码仓库目录内直接执行：

```bash
export AGENT_RUNNER_COMPOSE="/path/to/agent-runner/docker-compose.yml"

alias agent-codex='WORKSPACE_DIR="$PWD" docker compose -f "$AGENT_RUNNER_COMPOSE" run --rm codex'
alias agent-agy='WORKSPACE_DIR="$PWD" docker compose -f "$AGENT_RUNNER_COMPOSE" run --rm agy'
alias agent-sh='WORKSPACE_DIR="$PWD" docker compose -f "$AGENT_RUNNER_COMPOSE" run --rm shell'
```

配置完成后，进入任意项目目录直接运行 `agent-codex` 或 `agent-agy` 即可。

---

## 5. 本地自行构建部署

如果修改了 [Dockerfile](../Dockerfile) 或希望离线/内网构建：

```bash
# 构建全量版镜像
docker build -t agent-runner:latest .
```

构建完成后，在 `.env` 中将 `AGENT_IMAGE` 改为本地标签即可通过 Compose 启动：

```dotenv
AGENT_IMAGE=agent-runner:latest
```

---

## 6. 缓存卷与日常运维

Compose 默认为各语言包管理器配置了持久化 Named Volumes，避免每次启动容器重复下载依赖：

| Volume 名称 | 容器挂载路径 | 用途 |
| :--- | :--- | :--- |
| `go-pkg-cache` | `/go/pkg/mod` | Go module 缓存 |
| `go-build-cache` | `/root/.cache/go-build` | Go 编译缓存 |
| `cargo-registry` | `/usr/local/cargo/registry` | Rust Cargo crates 缓存 |
| `cargo-git` | `/usr/local/cargo/git` | Rust Cargo git 依赖缓存 |
| `npm-cache` | `/root/.npm` | npm 缓存 |
| `pnpm-store` | `/root/.local/share/pnpm/store` | pnpm 全局内容寻址缓存 |
| `bun-cache` | `/root/.bun/install/cache` | Bun 包缓存 |
| `uv-cache` | `/root/.cache/uv` | uv 及托管 Python 运行时缓存 |
| `playwright-cache` | `/root/.cache/ms-playwright` | Playwright 浏览器二进制缓存 |

> **前端无头浏览器测试说明**：
> - 容器已内置系统 `chromium`（双架构支持）与中文字体（`fonts-wqy-zenhei` / `fonts-liberation` / `fonts-noto-color-emoji`），并预设了 `CHROME_BIN`、`PUPPETEER_EXECUTABLE_PATH`、`PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH` 指向 `/usr/bin/chromium`，同时 Compose 已配置 `shm_size: "2gb"` 避免共享内存不足导致浏览器崩溃。
> - 容器内以 `root` 运行无头 Chromium 时，请在启动参数中附带 `--no-sandbox`；若具体前端项目需要 Playwright 自带特定版本浏览器，可执行 `npx playwright install chromium`（会自动持久化到 `playwright-cache` 卷）。

常用运维操作：

```bash
# 升级到最新构建镜像
docker compose pull

# 查看缓存卷占用空间
docker system df -v | grep -E "VOLUME NAME|cache|cargo|store"

# 清理所有缓存卷（不影响宿主机代码与 Agent 登录态）
docker compose down -v
```

---

## 7. CI/CD 自动构建说明

流水线定义位于 [.github/workflows/build.yml](../.github/workflows/build.yml)：

1. **触发机制**：
   - `push` 到 `main`（变更 `Dockerfile` 或 workflow 时）：增量缓存构建 → 冒烟测试 → 推送多架构镜像。
   - `pull_request` 到 `main`：仅执行双架构构建与冒烟测试，不推送镜像。
   - `schedule`（每周日 UTC 00:00）：自动无缓存重建，拉取最新工具链并验证通过后更新标签。
   - `workflow_dispatch`：支持在 GitHub Actions 页面手动触发，并可选择是否勾选 `no_cache`。
2. **镜像标签策略**：
   - `ghcr.io/<owner>/agent-runner:latest`（单一全量版多架构 Manifest）
3. **注意事项**：
   - `arm64` 构建使用 GitHub 托管的 `ubuntu-24.04-arm` Runner（公开仓库免费；若切换为私有仓库请确认组织/账号 Runner 权限与计费配额）。
   - 镜像已注入 `org.opencontainers.image.source` 标签，首次推送后会自动关联至本 GitHub 仓库的 Packages 页面；如需公开拉取，请在 GitHub Package Settings 中将包可见性设为 `Public`。
   - 随着每周定时重建，GHCR 会累积历史无标签（untagged）镜像版本，建议定期在 Packages 页面或配合清理工作流删除过期未打标版本。

