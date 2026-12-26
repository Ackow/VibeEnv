#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MAC_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_ROOT="$(cd "$MAC_DIR/.." && pwd)"
DIST_DIR="$APP_ROOT/dist"
APP_NAME="VibeEnvStudio"
BUNDLE_DISPLAY_NAME="VibeEnv"
APP_BUNDLE="$DIST_DIR/$BUNDLE_DISPLAY_NAME.app"
APP_VERSION="${APP_VERSION:-1.0.0}"
BUILD_UNIVERSAL="${1:-}"

echo "=== 1) 打包最新 2 天课程内置资源 ==="
"$APP_ROOT/shared/scripts/pack-course.sh"

echo "=== 2) 编译 SwiftUI 原生可执行文件 ==="
cd "$MAC_DIR"
mkdir -p /tmp/vibeenv-tmp /tmp/vibeenv-clang-cache /tmp/vibeenv-swift-cache /tmp/vibeenv-swift-config /tmp/vibeenv-swift-security
export TMPDIR="/tmp/vibeenv-tmp"
export CLANG_MODULE_CACHE_PATH="/tmp/vibeenv-clang-cache"
export SWIFT_MODULECACHE_PATH="/tmp/vibeenv-clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="/tmp/vibeenv-clang-cache"

SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || echo 26.0)"

SWIFTPM_FLAGS=(
  --disable-sandbox
  --cache-path /tmp/vibeenv-swift-cache
  --config-path /tmp/vibeenv-swift-config
  --security-path /tmp/vibeenv-swift-security
  -Xswiftc -module-cache-path -Xswiftc /tmp/vibeenv-clang-cache
)

if [[ "$BUILD_UNIVERSAL" == "--universal" ]]; then
  echo "正在编译 Universal Binary (arm64 + x86_64)..."
  swift build -c release "${SWIFTPM_FLAGS[@]}" --arch arm64 --arch x86_64
  BIN_DIR="$(swift build -c release "${SWIFTPM_FLAGS[@]}" --arch arm64 --arch x86_64 --show-bin-path)"
else
  SWIFTPM_FLAGS+=(
    -Xlinker -platform_version -Xlinker macos -Xlinker 13.0 -Xlinker "$SDK_VERSION"
  )
  swift build -c release "${SWIFTPM_FLAGS[@]}"
  BIN_DIR="$(swift build -c release "${SWIFTPM_FLAGS[@]}" --show-bin-path)"
fi

EXECUTABLE="$BIN_DIR/$APP_NAME"
if [[ ! -x "$EXECUTABLE" ]]; then
  echo "ERROR: 可执行文件不存在: $EXECUTABLE" >&2
  exit 1
fi

echo "=== 3) 组装标准 macOS .app 应用包 ==="
rm -rf "$APP_BUNDLE" "$DIST_DIR/VibeEnvStudio.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

# 拷贝内置课程资源与默认配置到 Bundle.main Resources
cp "$MAC_DIR/Sources/VibeEnvStudio/Resources/defaults.json" "$APP_BUNDLE/Contents/Resources/"
cp "$MAC_DIR/Sources/VibeEnvStudio/Resources/tuantuan-starter.zip" "$APP_BUNDLE/Contents/Resources/"
cp "$MAC_DIR/Sources/VibeEnvStudio/Resources/tuantuan-complete.zip" "$APP_BUNDLE/Contents/Resources/"
if [[ -f "$MAC_DIR/Sources/VibeEnvStudio/Resources/tuantuan-prompt-sheet.html" ]]; then
  cp "$MAC_DIR/Sources/VibeEnvStudio/Resources/tuantuan-prompt-sheet.html" "$APP_BUNDLE/Contents/Resources/"
fi
if [[ -f "$APP_ROOT/shared/icons/AppIcon.icns" ]]; then
  cp "$APP_ROOT/shared/icons/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/"
fi
cp "$MAC_DIR/Sources/VibeEnvStudio/Resources/"icon_*.png "$APP_BUNDLE/Contents/Resources/" 2>/dev/null || true

# 如果 SwiftPM 生成了资源 bundle 也一并放入
if [[ -d "$BIN_DIR/${APP_NAME}_${APP_NAME}.bundle" ]]; then
  cp -R "$BIN_DIR/${APP_NAME}_${APP_NAME}.bundle" "$APP_BUNDLE/Contents/Resources/"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>VibeEnv</string>
    <key>CFBundleExecutable</key>
    <string>VibeEnvStudio</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>cn.vibecoding.vibeenv</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>VibeEnv</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.developer-tools</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>VibeEnv 需要调用终端验证全机环境并执行系统级环境安装与切换。</string>
</dict>
</plist>
EOF

echo "=== 4) 签名并校验 ==="
# 优先使用 Developer ID Application（分发公证），其次使用本机 Apple Development (Team: YX68M5YUDH)，最后回退 Ad-hoc
SIGN_IDENTITY="${SIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application/ {print $2; exit}' || true)"
fi
if [[ -z "$SIGN_IDENTITY" ]]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}' || true)"
fi

if [[ -n "$SIGN_IDENTITY" ]]; then
  echo "使用证书签名: $SIGN_IDENTITY"
  codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_BUNDLE" \
    || codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
else
  echo "未检测到本地签名证书，使用 Ad-hoc 签名 (-)"
  codesign --force --deep --sign - "$APP_BUNDLE"
fi

echo ""
echo "打包完成：$APP_BUNDLE"
du -sh "$APP_BUNDLE"
file "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
