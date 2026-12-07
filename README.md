# RH-SplashBar

macOS **菜单栏小工具**，控制本机的 [Splash](https://github.com/incoai/splash) 本地推理引擎（Qwen4-35B-A3B）：一键启停、实时查看状态与吞吐、改启动参数、升级 Splash。引擎对外是 OpenAI 兼容接口 `http://127.0.0.1:<PORT>/v1`（默认 8000），供其他本地项目调用。

> **RH-SplashBar** is a macOS menu bar app that controls a local Splash LLM inference server (Qwen4-35B-A3B) running as a launchd agent: start/stop, live status & tokens/s, edit launch parameters (engine, weights, context, KV format, memory, concurrency), and one-click Splash upgrades via Homebrew. Apple Silicon, macOS 14+. *(UI is Chinese-only.)*

- ⚡ **一键启停**：通过 `launchctl` 管理 `com.ray.qwen4-splash` 这个 LaunchAgent，菜单栏图标显示 已停止 / 加载中 / 就绪 / 生成中。
- 📊 **实时状态**：每 2.5 秒轮询引擎 `/status`，显示引擎与 KV 内存、上下文、内存压力、活跃/完成请求数、平均解码速度、投机解码接受率、最近一次请求摘要。
- ⚙️ **启动参数**：引擎（官方 Splash / 文章版补丁 Splash）、权重（无审查 GGUF / MLX 无审查 / MLX 原版）、上下文、KV 格式、内存上限、并发、Engram 全表常驻、端口。写入 `splash.conf`，与运行中配置不一致时提示「应用并重启」。
- 🔄 **升级**：每 6 小时查 GitHub 最新 release，一键 `brew upgrade incoai/tap/splash` 并自动重启引擎。
- 🖥 **系统**：开机自动启动引擎、登录时打开 SplashBar、运行时阻止空闲睡眠；一键复制 `/v1` 地址。

## 系统要求

- **macOS 14+**，**Apple 芯片**
- 已安装 Splash：`brew install incoai/tap/splash`（路径 `/opt/homebrew/bin/splash`）
- 一个**配方目录**（默认 `~/models/qwen4-mac-recipes`，可用环境变量 `SPLASH_ROOT` 覆盖），里面要有：
  - `start-uncensored.sh` —— 启动脚本（参考副本见 [`scripts/start-splash.sh`](scripts/start-splash.sh)）
  - `splash.conf` —— 启动参数（SplashBar 会自动写）
  - `logs/` —— 引擎日志 `splash.log` 与 `running.conf`
  - 权重与草稿模型（`weights*/`、`draft/`，或 GGUF 文件）

## 安装

```bash
# 1. 安装 LaunchAgent（把 __ROOT__ 换成配方目录）
sed "s#__ROOT__#$HOME/models/qwen4-mac-recipes#g" scripts/com.ray.qwen4-splash.plist \
  > ~/Library/LaunchAgents/com.ray.qwen4-splash.plist

# 2. 编译并安装 App
./build.sh                       # → ~/Applications/SplashBar.app
open ~/Applications/SplashBar.app
```

## 使用

- App 在**菜单栏**（无 Dock 图标）。点图标 → 右上角电源键启停引擎。
- 齿轮进入设置改参数；运行中改了参数会提示「应用并重启」。
- 其他项目接入：Base URL `http://127.0.0.1:8000/v1`，模型 ID `local/Qwen4-35B-A3B-Hybrid-MLX`（启动脚本里的 `SERVED_ID`，切换权重也保持不变）。

详细架构与开发说明见 [`CLAUDE.md`](CLAUDE.md)。
