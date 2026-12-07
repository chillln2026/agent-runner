# agent-runner

面向 AI Coding Agent（OpenAI Codex CLI、Antigravity CLI 等）的多架构容器运行环境，支持 `linux/amd64` 与 `linux/arm64`，通过 GitHub Actions 原生双架构构建、自动冒烟验证并每周同步最新工具链至 GHCR。

---

## 镜像变体

镜像地址：`ghcr.io/chillln2026/agent-runner`

所有构建阶段统一基于 Debian Trixie（Debian 13），避免跨阶段二进制复制产生 glibc 版本漂移。

| 标签 | 定位 | 包含工具链 |
| :--- | :--- | :--- |
| `:slim` | 极简通用版 | Node.js（Current Slim）、npm、Bun（含 `bunx`）、uv / uvx、GitHub CLI (`gh`)、OpenAI Codex (`codex`)、Antigravity CLI (`agy`)、`git`、`openssh-client`、`curl`、`jq`、`ripgrep` (`rg`)、`fd`、`unzip` |
| `:full` / `:latest` | 全栈开发版 | 在 `:slim` 基础上增加 Go、Rust（含 `rustup`、`cargo`、`clippy`、`rustfmt`）及 C/OpenSSL 基础编译依赖（`gcc`、`libc6-dev`、`make`、`pkg-config`、`libssl-dev`） |

---

## 快速开始

### 1. 使用 Docker Compose（推荐）

```bash
# 1. 复制环境变量模板并按需修改
cp .env.example .env

# 2. 初始化宿主机挂载路径（首次使用前必须执行，避免 git 凭据文件被创建为目录）
mkdir -p /root/agent-docker/codex /root/agent-docker/gemini /root/.config/gh
touch /root/.gitconfig /root/.git-credentials

# 3. 拉取镜像并启动 Agent
docker compose pull
WORKSPACE_DIR=/path/to/your-project docker compose run --rm codex
# 或启动 Antigravity CLI
WORKSPACE_DIR=/path/to/your-project docker compose run --rm agy
# 或进入交互式 Shell
WORKSPACE_DIR=/path/to/your-project docker compose run --rm shell
```

> 非 `root` 用户运行请在 `.env` 中将 `HOST_HOME` 和 `AGENT_DATA_DIR` 修改为当前用户目录。完整配置、宿主机代理、快捷别名及运维说明请参见 [部署文档](docs/DEPLOY.md)。

### 2. 直接使用 `docker run`

```bash
# 拉取全栈版（自动匹配 amd64 / arm64）
docker pull ghcr.io/chillln2026/agent-runner:latest

# 挂载当前目录进入容器
docker run --rm -it -v "$PWD:/workspace" ghcr.io/chillln2026/agent-runner:latest
```

---

## 项目结构

```text
.
├── Dockerfile                  # 多阶段镜像构建（slim / full）
├── docker-compose.yml          # Codex / Agy / Shell 服务与依赖缓存卷配置
├── .env.example                # Compose 环境变量模板
├── .gitignore                  # 忽略本地 .env 密钥及临时文件
├── docs/
│   └── DEPLOY.md               # 完整部署、代理配置与日常运维文档
└── .github/
    └── workflows/
        └── build.yml           # 原生双架构构建、冒烟测试与 GHCR Manifest 发布流水线
```

---

## 本地构建

```bash
docker build --target slim -t agent-runner:slim .
docker build --target full -t agent-runner:full .
```

---

## 自动构建与验证

- **PR / Push 校验**：变更 `Dockerfile` 或 `.github/workflows/build.yml` 时自动在 `ubuntu-latest`（`amd64`）与 `ubuntu-24.04-arm`（`arm64`）上原生构建并执行全量工具链冒烟测试。
- **每周同步**：每周日 `00:00 UTC` 自动无缓存重建，验证通过后合并双架构 Manifest 并更新 `:slim`、`:full` 与 `:latest`。
- **手动触发**：支持通过 GitHub Actions `workflow_dispatch` 手动触发，并可按需开关 `no_cache`。
