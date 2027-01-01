#!/bin/zsh
# 用开发构建跑一段界面脚本（见 DevScript.swift），结束或超时即退出。
# 用法：scripts/dev_run.sh 脚本.txt [超时秒数]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUN="$ROOT/build/run"; mkdir -p "$RUN/support"
FUYAO_SUPPORT_DIR="${FUYAO_SUPPORT_DIR:-$RUN/support}" FUYAO_SCRIPT="$1" "$ROOT/build/dev/扶摇开发版.app/Contents/MacOS/FuYao" &
P=$!
for i in {1..$(( ${2:-45} * 5 ))}; do kill -0 $P 2>/dev/null || { wait $P; exit; }; sleep 0.2; done
kill $P; echo "timeout" >&2; exit 1
