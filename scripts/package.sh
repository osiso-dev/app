#!/bin/bash
# 打包 —— 编译 → 组 .app → 打成 tar.xz。
#
#   scripts/package.sh                      当前架构
#   scripts/package.sh x86_64-apple-darwin  指定架构
#   scripts/package.sh universal            arm64 + x86_64 合成一个
#
# 产物:pack/osiso-<版本>-<架构>.app.tar.xz
#
# 两个 macOS 打包的坑,脚本里都处理了:
#   * tar 会把扩展属性存成 ._foo 之类的 AppleDouble 文件 —— 用
#     COPYFILE_DISABLE=1 + --no-xattrs 关掉,否则解包出来一堆垃圾文件;
#   * bundle 里的扩展属性(quarantine、资源叉)要先 xattr -cr 清掉。

set -euo pipefail

# 字节数转成人看的
human() {
  awk "BEGIN { b=$1; split(\"B KB MB GB\", u, \" \"); i=1;
    while (b >= 1024 && i < 4) { b /= 1024; i++ }
    printf \"%.1f %s\", b, u[i] }"
}

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

NAME=osiso
VERSION="$(grep -m1 '^version' Cargo.toml | sed 's/.*"\(.*\)".*/\1/')"
DIST="$ROOT/pack"
APP="$DIST/$NAME.app"
BIN_DIR="$APP/Contents/MacOS"
RES_DIR="$APP/Contents/Resources"

TARGET="${1:-$(rustc -vV | awk '/^host:/ {print $2}')}"

case "$TARGET" in
  aarch64-apple-darwin) ARCH=arm64 ;;
  x86_64-apple-darwin)  ARCH=x86_64 ;;
  *) ARCH="$TARGET" ;;
esac

echo "==> 编译 $TARGET"
cargo build --release --target "$TARGET"

BIN="target/$TARGET/release/$NAME"

# ---- 图标 ------------------------------------------------------------------

make_icon() {
  local iconset="$DIST/$NAME.iconset"
  rm -rf "$iconset"; mkdir -p "$iconset"
  local size name
  for size in 16 32 128 256 512; do
    magick -background none assets/icon.svg -resize "${size}x${size}" "$iconset/icon_${size}x${size}.png"
    magick -background none assets/icon.svg -resize "$((size * 2))x$((size * 2))" "$iconset/icon_${size}x${size}@2x.png"
  done
  iconutil -c icns "$iconset" -o "$RES_DIR/$NAME.icns"
  rm -rf "$iconset"
}

# ---- 组 .app ---------------------------------------------------------------

echo "==> 组 .app"
rm -rf "$APP"; mkdir -p "$BIN_DIR" "$RES_DIR"

if [ "$TARGET" = "universal" ]; then
  echo "==> 编译两个架构"
  cargo build --release --target aarch64-apple-darwin
  cargo build --release --target x86_64-apple-darwin
  lipo -create -arch arm64 target/aarch64-apple-darwin/release/$NAME \
               -arch x86_64 target/x86_64-apple-darwin/release/$NAME \
               -output "$BIN_DIR/$NAME"
  ARCH=universal
else
  cp "$BIN" "$BIN_DIR/$NAME"
  chmod +x "$BIN_DIR/$NAME"
fi

command -v magick >/dev/null 2>&1 && make_icon || echo "    (没有 ImageMagick,跳过图标)"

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
  <key>LSMinimumSystemVersion</key><string>11.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF

printf 'APPL????' > "$APP/Contents/PkgInfo"

# ---- 打成 tar.xz -----------------------------------------------------------

echo "==> 清理扩展属性"
xattr -cr "$APP" 2>/dev/null || true

OUT="$DIST/$NAME-$VERSION-$ARCH.app.tar.xz"
rm -f "$OUT"
echo "==> 打包 $OUT"
COPYFILE_DISABLE=1 tar --no-xattrs -cJf "$OUT" -C "$DIST" "$NAME.app"

# ---- 报个账 ----------------------------------------------------------------

RAW=$(stat -f%z "$BIN_DIR/$NAME")
TAR_RAW=$(stat -f%z "$OUT")
printf '\n%s\n' "-----------------------------"
printf "  架构      %s\n" "$ARCH"
printf "  二进制    %s\n" "$(human "$RAW")"
printf "  tar.xz    %s\n" "$(human "$TAR_RAW")"
printf "  压缩率    %s%%\n" "$(awk -v t="$TAR_RAW" -v r="$RAW" 'BEGIN { printf "%.0f", t * 100 / r }')"
printf "  产物      %s\n" "$OUT"
printf '%s\n' "-----------------------------"

# 确认没混进 AppleDouble 文件
if tar -tf "$OUT" | grep -q '/\._'; then
  echo "!! 警告:tarball 里有 AppleDouble 文件" >&2
  exit 1
fi
