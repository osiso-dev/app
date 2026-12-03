#!/bin/bash
# 打包 —— tauri build → tar.xz。
#
#   scripts/package.sh
#
# 产物:pack/osiso-<版本>-<架构>.app.tar.xz
#
# tauri build 已经产出了 .app bundle,这里只做清理与打包。
# macOS 的两个坑跟另外两版一样:AppleDouble 文件与扩展属性。

set -euo pipefail

human() {
  awk -v b="$1" 'BEGIN { split("B KB MB GB", u, " "); i=1;
    while (b >= 1024 && i < 4) { b /= 1024; i++ }
    printf "%.1f %s", b, u[i] }'
}

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

NAME=osiso
VERSION="$(grep -m1 '^version' src-tauri/Cargo.toml | sed 's/.*"\(.*\)".*/\1/')"
DIST="$ROOT/pack"

case "$(uname -m)" in
  arm64) ARCH=arm64 ;;
  x86_64) ARCH=x86_64 ;;
  *) ARCH="$(uname -m)" ;;
esac

# 防线:前端目录会被整个嵌进二进制。打包产物要是落在里面,
# 下一次构建就会把自己上一版(几 MB)嵌进去 —— 这个坑踩过一次。
if ls "$ROOT/dist"/*.app "$ROOT/dist"/*.tar.xz >/dev/null 2>&1; then
  echo "!! dist/ 里有打包产物 —— 它们会被嵌进二进制。先删掉。" >&2
  exit 1
fi

BUILT="$ROOT/src-tauri/target/release/bundle/macos/$NAME.app"
if [ ! -d "$BUILT" ]; then
  echo "==> 先 tauri build"
  npx tauri build
fi

APP="$DIST/$NAME.app"
echo "==> 取 bundle"
rm -rf "$APP"; mkdir -p "$DIST"
cp -R "$BUILT" "$APP"

echo "==> 清理扩展属性"
xattr -cr "$APP" 2>/dev/null || true

OUT="$DIST/$NAME-$VERSION-$ARCH.app.tar.xz"
rm -f "$OUT"
echo "==> 打包 $OUT"
COPYFILE_DISABLE=1 tar --no-xattrs -cJf "$OUT" -C "$DIST" "$NAME.app"

RAW=$(stat -f%z "$APP/Contents/MacOS/$NAME")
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
