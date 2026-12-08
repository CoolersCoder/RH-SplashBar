# RH-SplashBar — 项目指南

> 本文件供 AI（Claude Code）在后续升级/修改时快速建立上下文。每次会话自动加载，请保持简洁与准确；改动架构时同步更新本文件。

## 这是什么

macOS **菜单栏 App**，是本地 Splash 推理引擎（Qwen4-35B-A3B，OpenAI 兼容 `:8000/v1`）的控制面板。
App **不直接拉起引擎进程**，只管理 LaunchAgent `com.ray.qwen4-splash`，由它执行配方目录里的 `start-uncensored.sh`。

## 命名约定

| 层 | 名称 |
|----|------|
| 仓库 / 文档 | **`RH-SplashBar`** |
| .app / 二进制 / 显示名 | **`SplashBar`**（沿用已安装版本，改名会让「登录项」失效） |
| Bundle id | **`com.ray.splashbar`** |
| LaunchAgent label | **`com.ray.qwen4-splash`** |

## 平台与硬性要求

| 项 | 值 |
|----|----|
| 系统 | macOS 14+，Apple Silicon (arm64) |
| 工具链 | `swiftc` 单文件编译，Swift 5 语言模式，无 SwiftPM、无第三方依赖 |
| 框架 | SwiftUI / AppKit / ServiceManagement（登录项）/ IOKit（阻止睡眠） |
| 签名 | ad-hoc |

## 构建

```bash
./build.sh     # 编译 Sources/SplashBar.swift → build/SplashBar → 装进 ~/Applications/SplashBar.app 并签名
```

改完重编后需退出旧实例再 `open ~/Applications/SplashBar.app`。

## 文件

| 路径 | 作用 |
|------|------|
| `Sources/SplashBar.swift` | 全部代码（约 760 行） |
| `Info.plist` | `LSUIElement=true`（无 Dock 图标） |
| `scripts/start-splash.sh` | 启动脚本**参考副本**；真正运行的是配方目录里的 `start-uncensored.sh` |
| `scripts/com.ray.qwen4-splash.plist` | LaunchAgent 模板（`__ROOT__` 占位） |
| `docs/MODEL-SOURCES.md` | 当前模型 / 引擎 / 去审查方式 / 下载来源（换权重时同步更新） |

## 代码结构（SplashBar.swift）

- **常量**：`ROOT`（配方目录，`SPLASH_ROOT` 可覆盖）、`CONF_PATH`、`RUNNING_CONF_PATH`、`LOG_PATH`、`LABEL`、`PLIST_PATH`、`MODEL_ID`、`SPLASH_BIN`。
- **`SplashConfig`**：`splash.conf` 的 KEY=VALUE 读写；`normalize()` 处理非法组合（文章版不支持 GGUF；官方版不支持 nvfp4）；`sameRuntime()` 判断改动是否需要重启。
- **`Engine`**（`@MainActor ObservableObject`）：
  - `refresh()`：每 2.5s —— `launchctl print` 拿 pid → GET `/status` 拿指标 → 解析日志尾部的请求摘要与 tok/s → 读 `logs/running.conf` 得知运行中的配置。
  - `start/stop/restart`：`launchctl bootstrap | kickstart [-k] | bootout`。
  - `checkUpdates/upgrade`：GitHub `incoai/splash` 最新 release 与 `splash --version` 比较；`brew upgrade incoai/tap/splash`，日志写 `logs/upgrade.log`。
  - `setAutostart`：改 LaunchAgent plist 的 `RunAtLoad`；`setLoginItem`：`SMAppService.mainApp`；`preventSleep`：IOPM 断言。
- **UI**：`MenuBarExtra` 主面板（状态 + 指标 + 更新提示）与设置页（模型 / 性能 / 系统 / 版本四节）。

## 启动参数（splash.conf）

`ENGINE` official|recipe · `MODEL` gguf-uncensored|openuncensored|standard · `CONTEXT` 如 128K · `KV_FORMAT` int8|bf16|nvfp4(仅 recipe) · `ENGRAM_RESIDENT` 0|1（为 1 时上下文上限约 57K）· `CONCURRENT` · `MEMORY` · `PORT` · `GGUF` / `MMPROJ`。

## 注意

- 对外模型 ID 固定为 `local/Qwen4-35B-A3B-Hybrid-MLX`，切换权重时**不要改**，下游项目（如 RH-UswingTrading-v2 的 `LLM_MODEL`）依赖它。
- UI 文案全中文。
