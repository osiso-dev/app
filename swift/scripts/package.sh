#!/bin/bash
# 打包 —— swift build → 组 .app → 打成 tar.xz。
#
#   scripts/package.sh              当前架构
#   scripts/package.sh universal    arm64 + x86_64 合成一个(SPM 直接出)
#
# 产物:pack/osiso-<版本>-<架构>.app.tar.xz
#
# 与 Slint 版一样的两个 macOS 坑:
#   * tar 要 COPYFILE_DISABLE=1 + --no-xattrs,否则混进 ._ AppleDouble 文件;
#   * bundle 的扩展属性先 xattr -cr 清掉。

set -euo pipefail

human() {
  awk -v b="$1" 'BEGIN { split("B KB MB GB", u, " "); i=1;
    while (b >= 1024 && i < 4) { b /= 1024; i++ }
    printf "%.1f %s", b, u[i] }'
}

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

NAME=osiso
VERSION="$(cat "$ROOT/VERSION" 2>/dev/null || echo 0.1.0)"
DIST="$ROOT/pack"
APP="$DIST/$NAME.app"
BIN_DIR="$APP/Contents/MacOS"
RES_DIR="$APP/Contents/Resources"

TARGET="${1:-$(uname -m)}"

echo "==> swift build -c release ($TARGET)"
if [ "$TARGET" = "universal" ]; then
  swift build -c release --arch arm64 --arch x86_64
  # 通用二进制落在哪儿,SwiftPM 的版本之间不一样:
  # 新的放 .build/apple/Products/Release/,老的放 .build/out/Products/Release/。
  # 两个都找一遍 —— 找不到再说,别报一个错路径。
  for cand in "$ROOT/.build/apple/Products/Release/$NAME" "$ROOT/.build/out/Products/Release/$NAME"; do
    [ -f "$cand" ] && { BIN="$cand"; break; }
  done
  BIN="${BIN:-$ROOT/.build/apple/Products/Release/$NAME}"
  ARCH=universal
else
  swift build -c release
  BIN="$ROOT/.build/release/$NAME"
  ARCH="$TARGET"
fi

[ -f "$BIN" ] || { echo "找不到二进制: $BIN" >&2; exit 1; }

echo "==> 组 .app"
rm -rf "$APP"; mkdir -p "$BIN_DIR" "$RES_DIR"
cp "$BIN" "$BIN_DIR/$NAME"
chmod +x "$BIN_DIR/$NAME"

# **资源 bundle 必须带进去** ——
# SPM 把资源(文案目录 Localizable.xcstrings)打成一个 `osiso_osiso.bundle`,
# 代码里用 `Bundle.module` 找它。不带的话,装好的 app 一启动就:
#     Fatal error: unable to find bundle named osiso_osiso
RES_BUNDLE="$ROOT/.build/release/${NAME}_${NAME}.bundle"
if [ -d "$RES_BUNDLE" ]; then
  rm -rf "$RES_DIR/${NAME}_${NAME}.bundle"
  cp -R "$RES_BUNDLE" "$RES_DIR/"
  echo "    带上资源 bundle: ${NAME}_${NAME}.bundle"
else
  echo "!! 找不到 $RES_BUNDLE —— 打出来的 app 会启动就崩" >&2
  exit 1
fi

# 图标(复用 Slint 版那份 SVG)
if command -v magick >/dev/null 2>&1; then
  iconset="$DIST/$NAME.iconset"
  rm -rf "$iconset"; mkdir -p "$iconset"
  for size in 16 32 128 256 512; do
    magick -background none assets/icon.svg -resize "${size}x${size}" "$iconset/icon_${size}x${size}.png"
    magick -background none assets/icon.svg -resize "$((size * 2))x$((size * 2))" "$iconset/icon_${size}x${size}@2x.png"
  done
  iconutil -c icns "$iconset" -o "$RES_DIR/$NAME.icns"
  rm -rf "$iconset"
else
  echo "    (没有 ImageMagick,跳过图标)"
fi

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>dev.osiso.app</string>
  <key>CFBundleIconFile</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleExecutableArchitectures</key><string>arm64 x86_64</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <!-- 关掉窗口位置恢复:恢复出来的窗口会落在屏幕外(负坐标) -->
  <key>NSQuitAlwaysKeepsWindows</key><false/>
</dict>
</plist>
EOF

printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> 清理扩展属性"
xattr -cr "$APP" 2>/dev/null || true

OUT="$DIST/$NAME-$VERSION-$ARCH.app.tar.xz"
rm -f "$OUT"
echo "==> 打包 $OUT"
COPYFILE_DISABLE=1 tar --no-xattrs -cJf "$OUT" -C "$DIST" "$NAME.app"

RAW=$(stat -f%z "$BIN_DIR/$NAME")
TAR_RAW=$(stat -f%z "$OUT")
printf '\n%s\n' "-----------------------------"
printf "  架构      %s\n" "$ARCH"
printf "  二进制    %s\n" "$(human "$RAW")"
printf "  tar.xz    %s\n" "$(human "$TAR_RAW")"
printf "  压缩率    %s%%\n" "$(awk -v t="$TAR_RAW" -v r="$RAW" 'BEGIN { printf "%.0f", t * 100 / r }')"
printf "  产物      %s\n" "$OUT"
printf '%s\n' "-----------------------------"

if tar -tf "$OUT" | grep -q '/\._'; then
  echo "!! 警告:tarball 里有 AppleDouble 文件" >&2
  exit 1
fi
