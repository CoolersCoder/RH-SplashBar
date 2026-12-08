# 本地 Qwen4 部署说明：模型、框架与来源

> 记录 SplashBar 管理的本地推理服务实际用了什么、从哪来。更换权重或引擎时同步更新。
> 最后核对：2026-12-07

## 一句话

在 M5 Pro（48 GB）上用 **Splash** 本地部署 **Qwen4-35B-A3B**（社区 abliterated GGUF 量化版），对外提供 OpenAI 兼容 API（`:8000/v1`）。
模型本身**不是我们做的**；我们负责的是选型、部署配置、LaunchAgent/启动脚本和 SplashBar 控制面板。

## 当前运行配置（splash.conf）

| 项 | 值 |
|---|---|
| 引擎 | `ENGINE=official` —— Homebrew 版 Splash 1.7.7（`splash serve`） |
| 主权重 | `MODEL=gguf-uncensored` → `~/models/qwen4-gguf/Qwen4-35B-A3B-Uncensored-Q4_K_M.gguf`（约 36 GB） |
| 视觉 | `mmproj-Qwen4-35B-A3B-Uncensored-BF16.gguf`（约 0.9 GB），支持图片 / PDF |
| 投机解码 | DFlash2 草稿模型（配方目录 `draft/`，5 层，约 0.4B，BF16） |
| 上下文 / KV | 128K，int8 KV（长请求 KV 可溢出到 SSD） |
| 其他 | 并发 1，内存 auto，Engram 不常驻，思考档位 low / high / xhigh（默认 high） |

## 基座模型

Qwen4-35B-A3B：MoE，总参数 35B、每 token 激活约 3B；混合注意力（每 4 层中 3 层线性注意力 + 1 层全注意力），带 Engram（n-gram 嵌入表）、视觉编码器和原生 MTP 头。

## 对外模型 ID

`local/Qwen4-35B-A3B-Hybrid-MLX` 只是**我们自定的服务别名**（启动脚本里的 `SERVED_ID`），用来让下游项目（如 RH-UswingTrading-v2 的 `LLM_MODEL`）在更换权重时不用改配置。
名字沿用自最初使用的 Anionex Hybrid-Q4-MLX 权重；当前实际加载的是 GGUF，名字与实际权重不一致属预期，**不要改**。

## 去审查方式（三套可切换权重）

| `MODEL` | 权重 | 方式 |
|---|---|---|
| **gguf-uncensored（当前）** | 社区 GGUF Q4_K_M | abliteration：识别"拒答方向"并从权重中移除（GGUF 元数据 tags: `uncensored`, `abliterated`） |
| openuncensored | 配方目录 `weights-openuncensored/`（MLX） | 对普通版套用 OpenUncensored 的 `edit.safetensors`（约 1.3 MB）：改 78 个投影（专家 / 共享专家 down、注意力 o_proj），按原位宽重新量化。配方 README 实测 harmful_behaviors 50 题拒答 48 → 0 |
| standard | 配方目录 `weights/`（MLX） | 原版，未去审查 |

## 引擎

| `ENGINE` | 说明 |
|---|---|
| official（当前） | Homebrew 官方 Splash，支持 GGUF 与 MLX，KV 仅 int8 / bf16 |
| recipe | 配方仓库补丁版 Splash（`splash.patch` / `nvfp4.patch`），仅 MLX，额外支持 nvfp4 KV（配方作者用它跑过 1M 上下文） |

## 下载来源

| 组件 | 来源 |
|---|---|
| 主权重 GGUF + mmproj（当前） | Hugging Face `AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF` ¹ |
| 推理引擎 | Splash（incoai），`brew install incoai/tap/splash` |
| DFlash2 草稿 | Hugging Face `RadixArk/Qwen4-35B-A3B-Dflash2` |
| 配方仓库 | GitHub `Anionex/qwen4-mac-recipes` |
| MLX 普通版 | Hugging Face `anionex/Qwen4-35B-A3B-Hybrid-Q4-MLX`（由 Unsloth 与 mlx-community 分片合并） |
| OpenUncensored 补丁 | Hugging Face `OpenUncensored/Qwen4-35B-A3B-Uncensored` 的 `edit.safetensors` |
| 基座 | `Qwen/Qwen4-35B-A3B` |

¹ 由文件名与历史会话记录推断，文件本身未记录下载地址；如需确认，可与该仓库中同名文件的 SHA256 比对。
