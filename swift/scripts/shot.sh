#!/bin/bash
# 截一张真窗口的图 —— 用来肉眼验收界面。
#
#   scripts/shot.sh <页面> <输出.png> [demo]
#
# 页面:home / library / local / history / device / check / flash
# demo:塞演示数据(截图/文档用)
#
# 走的是系统的屏幕录制权限(截图工具自己要)——
# **给人用的那个应用仍然一行权限都不需要**。

set -euo pipefail

PAGE="${1:-home}"
OUT="${2:-/tmp/osiso-shot.png}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

BIN="$ROOT/.build/release/osiso"
[ -x "$BIN" ] || { echo "先 swift build -c release" >&2; exit 1; }

# 先把上一次残留的实例赶走 —— 否则会截到旧窗口。
#
# **要按名字杀,不能只杀 $BIN** —— 界面上跑着的可能是别处构建出来的:
# Xcode 的 DerivedData(`.../Build/Products/Debug/osiso.app`)、打包出来的
# `pack/osiso.app`、上一次界面测试留下的。`tell application "osiso" to activate`
# 激活的是**注册在窗口服务器里的那个**,不一定是刚起的这个 ——
# 于是你会截到一台完全不相干的旧窗口,而且看不出哪里不对。
pkill -9 -f "$BIN" 2>/dev/null || true
pkill -9 -f "DerivedData/osiso" 2>/dev/null || true
pkill -9 -f "/osiso.app/Contents/MacOS/osiso" 2>/dev/null || true
sleep 0.4

DEMO=""
if [ "${3:-}" = "demo" ]; then DEMO="--demo"; fi

"$BIN" --page "$PAGE" $DEMO >/dev/null 2>&1 &
PID=$!
trap 'kill -9 $PID 2>/dev/null || true; pkill -9 -f "$BIN" 2>/dev/null || true' EXIT

# 等窗口出来
WIN=""
for _ in $(seq 1 60); do
  sleep 0.25
  WIN=$(swift scripts/winid.swift osiso 2>/dev/null || true)
  [ -n "$WIN" ] && break
done
[ -z "${WIN:-}" ] && { echo "窗口没出来" >&2; exit 1; }

# 目录要联网拉,给它点时间(冷启动要拉一次 catalog.json);
# 顺便把窗口叫到前面来。
sleep 6
osascript -e 'tell application "osiso" to activate' >/dev/null 2>&1 || true
sleep 1.5

# 先按窗口号截;不行就退回按屏幕区域截。
if ! screencapture -x -o -l"$WIN" "$OUT" 2>/dev/null; then
  BOUNDS=$(swift scripts/winid.swift --bounds osiso 2>/dev/null || true)
  if [ -z "$BOUNDS" ]; then
    echo "截不到(窗口号 $WIN)" >&2
    exit 1
  fi
  X=$(echo "$BOUNDS" | cut -d, -f1); Y=$(echo "$BOUNDS" | cut -d, -f2)
  W=$(echo "$BOUNDS" | cut -d, -f3); H=$(echo "$BOUNDS" | cut -d, -f4)
  screencapture -x -o -R"${X},${Y},${W},${H}" "$OUT"
fi

echo "wrote $OUT (window $WIN)"
