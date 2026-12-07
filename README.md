# agent-runner

面向 AI Coding Agent（`codex` / `agy`）的多架构容器运行环境（`linux/amd64` + `linux/arm64`），开箱即用，每周自动同步最新工具链。

## 一键运行（交互式管理菜单）

直接运行即可打开中文交互菜单（支持安装全栈/极简版、更新、诊断、启动、编辑配置与卸载，自动检测 Docker / Compose v2 / `gh` 登录态与 Git 凭据）：

```bash
curl -fsSL https://raw.githubusercontent.com/chillln2026/agent-runner/main/install.sh | bash
```

如需跳过菜单直接执行（适合自动化场景）：

```bash
# 直接安装全栈版（:latest）或极简版（:slim）
curl -fsSL https://raw.githubusercontent.com/chillln2026/agent-runner/main/install.sh | bash -s -- install
curl -fsSL https://raw.githubusercontent.com/chillln2026/agent-runner/main/install.sh | bash -s -- --slim

# 直接更新 / 卸载
curl -fsSL https://raw.githubusercontent.com/chillln2026/agent-runner/main/install.sh | bash -s -- update
curl -fsSL https://raw.githubusercontent.com/chillln2026/agent-runner/main/install.sh | bash -s -- uninstall
```

## 日常使用

安装完成后，进入任意项目目录即可使用全局 `agent-runner` 命令：

```bash
agent-runner                  # 打开交互式管理菜单
agent-runner codex-config     # 交互配置 Codex 自定义 API 接口、模型与密钥
agent-runner codex            # 启动 OpenAI Codex CLI
agent-runner agy              # 启动 Antigravity CLI
agent-runner shell            # 进入容器 Bash 终端
agent-runner doctor           # 诊断 Docker、gh 登录态、Git 与 Codex 配置
agent-runner config           # 查看或编辑 ~/.agent-runner/.env
agent-runner update           # 更新脚本配置与最新镜像
agent-runner uninstall        # 卸载（加 --purge 彻底清理缓存卷与镜像）
```

### Codex 自定义 API / 模型 / 密钥一键配置

```bash
# 命令行一键写入自定义接口（自动生成 config.toml 并将密钥安全写入 .env）
agent-runner codex-config \
  --base-url https://api.example.com/v1 \
  --model gpt-5.3-codex \
  --api-key sk-your-key

# 查看当前配置（密钥自动脱敏） / 恢复官方默认
agent-runner codex-config --show
agent-runner codex-config --reset
```

## 镜像变体

| 标签 | 内置工具链 |
| :--- | :--- |
| `ghcr.io/chillln2026/agent-runner:slim` | Node.js、Bun、uv、gh、codex、agy、git、rg、fd、jq |
| `ghcr.io/chillln2026/agent-runner:latest`（`:full`） | 在 `:slim` 基础上增加 Go、Rust（含 `clippy`、`rustfmt`）及基础 C/OpenSSL 编译链 |

---

更多配置（代理、私有仓库登录、手动 Compose 部署、本地构建及 CI/CD 说明）请查阅 [完整部署文档](docs/DEPLOY.md)。
