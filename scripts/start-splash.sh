#!/bin/sh
# 启动本地 Qwen4-35B-A3B 推理服务，OpenAI 兼容接口 http://127.0.0.1:<PORT>/v1
# (RH-SplashBar 仓库里的参考副本; 实际部署在配方目录, 如 ~/models/qwen4-mac-recipes/start-uncensored.sh)
# 参数默认读取同目录的 splash.conf；命令行参数优先：
#   ./start-uncensored.sh [上下文] [KV格式]      例: ./start-uncensored.sh 256K
# ENGINE=official : Homebrew 官方 Splash (splash serve)，支持 GGUF 与 MLX
# ENGINE=recipe   : 本仓库补丁版 Splash，仅 MLX，额外支持 nvfp4 KV
set -eu
cd "$(dirname "$0")"
root=$PWD
SERVED_ID="local/Qwen4-35B-A3B-Hybrid-MLX"   # Studio 里配置的模型 ID，保持不变
ENGINE=official; MODEL=gguf-uncensored; CONTEXT=128K; KV_FORMAT=int8; ENGRAM_RESIDENT=0
CONCURRENT=1; MEMORY=auto; PORT=8000
GGUF=$HOME/models/qwen4-gguf/Qwen4-35B-A3B-Uncensored-Q4_K_M.gguf
MMPROJ=$HOME/models/qwen4-gguf/mmproj-Qwen4-35B-A3B-Uncensored-BF16.gguf
[ -f "$root/splash.conf" ] && . "$root/splash.conf"
CONTEXT=${1:-$CONTEXT}
KV_FORMAT=${2:-$KV_FORMAT}

case "$MODEL" in
  gguf-uncensored) model_path="$GGUF" ;;
  openuncensored)  model_path="$root/weights-openuncensored" ;;
  standard)        model_path="$root/weights" ;;
  *) echo "MODEL 必须是 gguf-uncensored / openuncensored / standard" >&2; exit 2 ;;
esac

mkdir -p "$root/logs"
printf 'ENGINE=%s\nMODEL=%s\nCONTEXT=%s\nKV_FORMAT=%s\nENGRAM_RESIDENT=%s\nCONCURRENT=%s\nMEMORY=%s\nPORT=%s\n' \
  "$ENGINE" "$MODEL" "$CONTEXT" "$KV_FORMAT" "$ENGRAM_RESIDENT" "$CONCURRENT" "$MEMORY" "$PORT" > "$root/logs/running.conf"
echo "$(date '+%F %T') 启动 · 引擎=$ENGINE 模型=$MODEL 上下文=$CONTEXT KV=$KV_FORMAT Engram常驻=$ENGRAM_RESIDENT 并发=$CONCURRENT 内存=$MEMORY 端口=$PORT" >&2

case "$ENGINE" in
  official)
    case "$KV_FORMAT" in int8|bf16) ;; *) echo "官方 Splash 的 KV_FORMAT 只支持 int8 / bf16" >&2; exit 2 ;; esac
    set -- --model "$SERVED_ID" --model-dir "$model_path" --draft-model "$root/draft" \
      --port "$PORT" --max-context "$CONTEXT" --kv-format "$KV_FORMAT" --max-memory "$MEMORY" \
      --max-concurrent-requests "$CONCURRENT" --idle-release off
    if [ "$MODEL" = gguf-uncensored ] && [ -n "$MMPROJ" ] && [ -f "$MMPROJ" ]; then set -- "$@" --mmproj "$MMPROJ"; fi
    if [ "$ENGRAM_RESIDENT" = 1 ]; then set -- "$@" --ple-memory off; fi
    exec /opt/homebrew/bin/splash serve "$@"
    ;;
  recipe)
    [ "$MODEL" = gguf-uncensored ] && { echo "文章版引擎只支持 MLX 权重（MODEL=openuncensored 或 standard）" >&2; exit 2; }
    case "$KV_FORMAT" in int8|nvfp4|bf16) ;; *) echo "KV_FORMAT 必须是 int8 / nvfp4 / bf16" >&2; exit 2 ;; esac
    . .venv/bin/activate
    export QWEN4_MODEL="$model_path" QWEN4_KV_FORMAT="$KV_FORMAT" QWEN4_ENGRAM_RESIDENT="$ENGRAM_RESIDENT" \
      SPLASH_CONTEXT="$CONTEXT" SPLASH_MAX_CONCURRENT_REQUESTS="$CONCURRENT" SPLASH_MEMORY="$MEMORY" PORT="$PORT"
    exec ./serve_splash.sh ./draft
    ;;
  *) echo "ENGINE 必须是 official 或 recipe" >&2; exit 2 ;;
esac
