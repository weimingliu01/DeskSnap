#!/bin/zsh
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="DeskSnap"
BUILD_DIR="$PROJECT_DIR/build"
DIST_DIR="$PROJECT_DIR/dist"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
STAGE_DIR="$BUILD_DIR/dmg-stage"

# Build latest Release app bundle unless SKIP_APP_BUILD=1
if [ "${SKIP_APP_BUILD:-0}" != "1" ]; then
  "$PROJECT_DIR/Scripts/build_app.sh"
fi

if [ ! -d "$APP_BUNDLE" ]; then
  echo "Error: $APP_BUNDLE not found."
  exit 1
fi

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || echo "1.0.0")
ARCH=$(uname -m)
DMG_NAME="${APP_NAME}-${VERSION}-macos-${ARCH}.dmg"
DMG_PATH="$DIST_DIR/$DMG_NAME"
TMP_DMG="$BUILD_DIR/${APP_NAME}-temp.dmg"

echo "==> Staging DMG contents for $APP_NAME v$VERSION ($ARCH)..."
rm -rf "$STAGE_DIR" "$TMP_DMG" "$DMG_PATH"
mkdir -p "$STAGE_DIR" "$DIST_DIR"

cp -R "$APP_BUNDLE" "$STAGE_DIR/$APP_NAME.app"
ln -s /Applications "$STAGE_DIR/Applications"

cat > "$STAGE_DIR/首次安装说明.txt" <<'EOF'
DeskSnap 安装与首次打开说明
============================

1. 将「DeskSnap.app」拖入右侧「Applications（应用程序）」文件夹。
2. 由于本项目为开源本地自签名应用，若首次打开提示“无法验证开发者”或“已损坏”，请打开终端执行一次：
   xattr -cr /Applications/DeskSnap.app
   然后双击打开即可（或在 系统设置 → 隐私与安全性 中点击「仍要打开」）。
3. 首次使用时，建议在 DeskSnap「设置 → 系统权限」中授予「辅助功能」权限，并在系统弹窗中允许「自动化」权限。
4. 如需一键恢复 WPS 云文档，可在「设置 → 系统权限」中允许应用数据 / 完全磁盘访问权限。
EOF

echo "==> Creating compressed DMG at $DMG_PATH..."
hdiutil create \
  -volname "$APP_NAME $VERSION" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$DMG_PATH"

rm -rf "$STAGE_DIR"

echo "==> Computing SHA-256..."
shasum -a 256 "$DMG_PATH" | tee "$DMG_PATH.sha256"

echo "==> Done! DMG created at:"
echo "    $DMG_PATH"
