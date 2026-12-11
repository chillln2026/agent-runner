# agent-runner

面向 AI Coding Agent（`codex` / `agy`）的多架构全量容器运行环境（`linux/amd64` + `linux/arm64`），内置 Node.js / pnpm / Bun、uv / Python 3、Go、Rust、C/C++ 编译链以及无头 Chromium + Playwright 前端测试环境，开箱即用，每周自动同步最新工具链。

## 一键运行（交互式管理菜单）

直接运行即可打开中文交互菜单（支持安装、更新、诊断、启动、编辑配置与卸载，自动检测 Docker / Compose v2 / `gh` 登录态与 Git 凭据）：

```bash
curl -fsSL https://raw.githubusercontent.com/chillln2026/agent-runner/main/install.sh | bash
```

如需跳过菜单直接执行（适合自动化场景）：

```bash
# 直接安装全量版（:latest）
curl -fsSL https://raw.githubusercontent.com/chillln2026/agent-runner/main/install.sh | bash -s -- install

# 直接更新 / 卸载
curl -fsSL https://raw.githubusercontent.com/chillln2026/agent-runner/main/install.sh | bash -s -- update
curl -fsSL https://raw.githubusercontent.com/chillln2026/agent-runner/main/install.sh | bash -s -- uninstall
```

## 统一目录结构（便于排查与卸载）

除全局命令软链 `/usr/local/bin/agent-runner` 与 Docker 依赖缓存卷外，所有下载与生成的文件统一存放在 `/opt/agent-runner`（可通过环境变量 `AGENT_RUNNER_HOME` 覆盖）：

```text
/opt/agent-runner/
├── agent-runner.sh             # 主管理脚本（/usr/local/bin/agent-runner 软链指向此处）
├── docker-compose.yml          # Compose 编排配置
├── .env                        # 运行配置与密钥（权限 600）
├── .env.example                # 配置模板
├── codex-config.toml.example   # Codex 配置模板
└── data/                       # Agent 持久化数据
    ├── codex/                  # Codex config.toml / 登录态 / 会话
    ├── gemini/                 # Antigravity / Gemini 配置与会话
    └── keyrings/               # Linux Keyring 凭据库（持久化 agy OAuth 登录态）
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
agent-runner config           # 查看或编辑 /opt/agent-runner/.env
agent-runner update           # 更新脚本配置与最新镜像
agent-runner uninstall        # 卸载（加 --purge -y 彻底删除整目录、缓存卷与镜像）
```

### Codex 自定义 API / 模型 / 密钥一键配置

```bash
# 命令行一键写入自定义接口（自动生成 config.toml 并将密钥安全写入 .env）
agent-runner codex-config \
  --base-url https://api.example.com/v1 \
  --model gpt-6.2-sol \
  --api-key sk-your-key

# 查看当前配置（密钥自动脱敏） / 恢复官方默认
agent-runner codex-config --show
agent-runner codex-config --reset
```

## 镜像说明

| 标签 | 内置工具链 |
| :--- | :--- |
| `ghcr.io/chillln2026/agent-runner:latest` | Node.js、pnpm、Bun、uv、Python 3、Go、Rust（含 `clippy`、`rustfmt`）、C/C++（`gcc`/`g++`/`cmake`/`make`/OpenSSL）、Chromium（含中文字体）+ Playwright CLI、gh、codex、agy、git、rg、fd、jq、sqlite3、procps、lsof、nc |

---

更多配置（代理、私有仓库登录、手动 Compose 部署、本地构建及 CI/CD 说明）请查阅 [完整部署文档](docs/DEPLOY.md)。
