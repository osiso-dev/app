#!/bin/bash
# 截一张真窗口的图 —— 用来肉眼验收界面。
#
#   scripts/shot.sh <输出.png>
#
# 走的是系统的屏幕录制权限(截图工具自己要)——
# **应用本身一行权限都不需要**。
#
# 注意:这里用的是「按窗口位置截屏幕」而不是「按窗口号截」——
# Tauri 的 webview 是一层独立的 CALayer,CGWindowListCreateImage
# 拍不到它(拍出来是空的),截屏幕才拍得到。

set -euo pipefail

OUT="${1:-/tmp/osiso-tauri.png}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP="$ROOT/src-tauri/target/release/bundle/macos/osiso.app"
[ -d "$APP" ] || { echo "先 npx tauri build" >&2; exit 1; }

pkill -9 -f "$APP/Contents/MacOS/osiso" 2>/dev/null || true
sleep 0.4

"$APP/Contents/MacOS/osiso" >/dev/null 2>&1 &
PID=$!
trap 'kill -9 $PID 2>/dev/null || true' EXIT

WIN=""
for _ in $(seq 1 60); do
  sleep 0.25
  WIN=$(swift scripts/winid.swift osiso 2>/dev/null || true)
  [ -n "$WIN" ] && break
done
[ -z "${WIN:-}" ] && { echo "窗口没出来" >&2; exit 1; }

BOUNDS=$(swift scripts/winid.swift --bounds osiso)
sleep 6   # 等目录拉下来
osascript -e 'tell application "osiso" to activate' >/dev/null 2>&1 || true
sleep 1.5

X=$(echo "$BOUNDS" | cut -d, -f1); Y=$(echo "$BOUNDS" | cut -d, -f2)
W=$(echo "$BOUNDS" | cut -d, -f3); H=$(echo "$BOUNDS" | cut -d, -f4)
screencapture -x -o -R"${X},${Y},${W},${H}" "$OUT"
echo "wrote $OUT (${W}x${H} at ${X},${Y})"
