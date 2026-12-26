#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
WIN_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_ROOT="$(cd "$WIN_DIR/.." && pwd)"
PROJ="$WIN_DIR/VibeEnvStudio/VibeEnvStudio.csproj"
DIST_DIR="$APP_ROOT/dist"
NUGET_DIR="/tmp/vibeenv-nuget"

echo "=== 1) 同步最新 2 天课程资源与真实官方图标 ==="
"$APP_ROOT/shared/scripts/pack-course.sh"

echo "=== 2) 编译 Windows 原生 WPF (.NET Framework 4.8 · 零外部依赖单文件) ==="
mkdir -p "$DIST_DIR"
rm -rf "$WIN_DIR/VibeEnvStudio/bin/Release/net48"

dotnet build "$PROJ" -c Release --no-restore -p:RestorePackagesPath="$NUGET_DIR"

OUT_EXE="$WIN_DIR/VibeEnvStudio/bin/Release/net48/VibeEnv.exe"
if [[ ! -f "$OUT_EXE" ]]; then
  echo "ERROR: 编译产物不存在: $OUT_EXE" >&2
  exit 1
fi

rm -f "$DIST_DIR/VibeEnvStudio-win-x64.exe" "$DIST_DIR/VibeEnvStudio-win.exe"
cp "$OUT_EXE" "$DIST_DIR/VibeEnv-win.exe"

echo ""
echo "检查输出目录（确认无任何第三方 DLL）："
ls -lh "$WIN_DIR/VibeEnvStudio/bin/Release/net48/"
echo ""
echo "打包完成：$DIST_DIR/VibeEnv-win.exe"
ls -lh "$DIST_DIR/VibeEnv-win.exe"
file "$DIST_DIR/VibeEnv-win.exe"
