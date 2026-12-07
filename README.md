# agent-runner

面向 AI Coding Agent（`codex` / `agy`）的多架构容器运行环境（`linux/amd64` + `linux/arm64`），开箱即用，每周自动同步最新工具链。

## 一键安装

自动检测 Docker / Compose v2、`gh` 登录态与 Git 凭据，初始化挂载目录、拉取镜像并注册 `agent-runner` 命令：

```bash
# 全栈版（默认，含 Node / Bun / uv / gh / codex / agy / Go / Rust）
curl -fsSL https://raw.githubusercontent.com/chillln2026/agent-runner/main/install.sh | bash

# 极简版（不含 Go / Rust）
curl -fsSL https://raw.githubusercontent.com/chillln2026/agent-runner/main/install.sh | bash -s -- --slim
```

## 快速使用

安装完成后，进入任意项目目录直接运行：

```bash
agent-runner codex       # 启动 OpenAI Codex CLI
agent-runner agy         # 启动 Antigravity CLI
agent-runner shell       # 进入容器 Bash 终端
agent-runner doctor      # 诊断 Docker、gh 登录态与配置状态
```

## 一键更新与卸载

```bash
# 更新脚本配置与最新镜像（也可通过远程脚本直接执行）
agent-runner update
# 或：curl -fsSL https://raw.githubusercontent.com/chillln2026/agent-runner/main/install.sh | bash -s -- update

# 卸载（默认保留缓存卷与登录态；加 --purge 可彻底清理）
agent-runner uninstall
# 或：curl -fsSL https://raw.githubusercontent.com/chillln2026/agent-runner/main/install.sh | bash -s -- uninstall
```

## 镜像变体

| 标签 | 内置工具链 |
| :--- | :--- |
| `ghcr.io/chillln2026/agent-runner:slim` | Node.js、Bun、uv、gh、codex、agy、git、rg、fd、jq |
| `ghcr.io/chillln2026/agent-runner:latest`（`:full`） | 在 `:slim` 基础上增加 Go、Rust（含 `clippy`、`rustfmt`）及基础 C/OpenSSL 编译链 |

---

更多配置（代理、私有仓库登录、手动 Compose 部署、本地构建及 CI/CD 说明）请查阅 [完整部署文档](docs/DEPLOY.md)。
