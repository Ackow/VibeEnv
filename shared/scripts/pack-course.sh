#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
COURSE_SRC="$(cd "$APP_ROOT/.." && pwd)/两天培训方案/tuantuan-notes"
OUT_DIR="$APP_ROOT/shared/resources"
MAC_RES_DIR="$APP_ROOT/macos/Sources/VibeEnvStudio/Resources"
WIN_RES_DIR="$APP_ROOT/windows/VibeEnvStudio/Resources"
COMPLETE_PASSCODE="${COMPLETE_PASSCODE:-tuantuan2026}"

mkdir -p "$OUT_DIR" "$MAC_RES_DIR" "$WIN_RES_DIR"

if [[ ! -d "$COURSE_SRC" ]]; then
  echo "ERROR: Course source directory not found: $COURSE_SRC" >&2
  exit 1
fi

TMP_STAGE="$(mktemp -d)"
trap 'rm -rf "$TMP_STAGE"' EXIT

echo "1) 整理学员初始包 (01-starter + 提示词练习单 + 1.5天改造指南 + liquid-glass skill)..."
mkdir -p "$TMP_STAGE/starter"
rsync -a \
  --exclude='.DS_Store' \
  --exclude='.git' \
  --exclude='.env' \
  --exclude='settings.json' \
  --exclude='*.db' \
  --exclude='__pycache__' \
  --exclude='.venv' \
  "$COURSE_SRC/01-starter" "$TMP_STAGE/starter/"

rsync -a \
  --exclude='.DS_Store' \
  --exclude='__pycache__' \
  "$COURSE_SRC/skill" "$TMP_STAGE/starter/"

cp "$COURSE_SRC/团团笔记_学员提示词与验收单.md" "$TMP_STAGE/starter/"
cp "$COURSE_SRC/学生1.5天二次开发改造指南.md" "$TMP_STAGE/starter/"
python3 "$SCRIPT_DIR/build-prompt-sheet.py" \
  "$COURSE_SRC/团团笔记_学员提示词与验收单.md" \
  "$TMP_STAGE/starter/团团笔记_提示词练习单.html"
cp "$TMP_STAGE/starter/团团笔记_提示词练习单.html" "$OUT_DIR/tuantuan-prompt-sheet.html"

rm -f "$OUT_DIR/tuantuan-starter.zip"
(cd "$TMP_STAGE/starter" && /usr/bin/zip -rq "$OUT_DIR/tuantuan-starter.zip" .)

echo "2) 整理教师完整参考包 (02-complete, 口令保护, 严禁携带任何密钥与本地库)..."
mkdir -p "$TMP_STAGE/complete"
rsync -a \
  --exclude='.DS_Store' \
  --exclude='.git' \
  --exclude='node_modules' \
  --exclude='/02-complete/dist' \
  --exclude='.env' \
  --exclude='settings.json' \
  --exclude='*.db' \
  --exclude='*.sqlite*' \
  --exclude='chroma_db' \
  --exclude='server.log' \
  --exclude='__pycache__' \
  --exclude='.venv' \
  "$COURSE_SRC/02-complete" "$TMP_STAGE/complete/"

# 强校验：确保待打包目录中绝无任何个人密钥、设置文件、数据库或向量库
echo "   校验无个人密钥与本地运行数据..."
LEAKS="$(find "$TMP_STAGE" \( -name '.env' -o -name 'settings.json' -o -name '*.db' -o -name 'chroma_db' -o -name 'node_modules' \))"
if [[ -n "$LEAKS" ]]; then
  echo "ERROR: 检测到禁止打包的敏感或缓存文件:" >&2
  echo "$LEAKS" >&2
  exit 1
fi
if grep -rnE 'sk-[A-Za-z0-9]{16,}' "$TMP_STAGE" >/dev/null 2>&1; then
  echo "ERROR: 检测到疑似 API Key (sk-...)，已中止打包！" >&2
  exit 1
fi

rm -f "$OUT_DIR/tuantuan-complete.zip" "$OUT_DIR/tuantuan-complete.enc"
(cd "$TMP_STAGE/complete" && /usr/bin/zip -rq -P "$COMPLETE_PASSCODE" "$OUT_DIR/tuantuan-complete.zip" .)
# 同时生成一份标准 AES-256-CBC (PBKDF2-SHA256) 加密包，供 Windows 端零依赖原生解密
(cd "$TMP_STAGE/complete" && /usr/bin/zip -rq "$TMP_STAGE/complete-plain.zip" .)
/usr/bin/openssl enc -aes-256-cbc -pbkdf2 -iter 100000 -md sha256 -salt \
  -pass "pass:$COMPLETE_PASSCODE" \
  -in "$TMP_STAGE/complete-plain.zip" \
  -out "$OUT_DIR/tuantuan-complete.enc"

echo "3) 清理旧大肥鱼资源并同步团团笔记资源到 macOS / Windows 工程..."
rm -f "$OUT_DIR"/dafeiyu-*(N) "$MAC_RES_DIR"/dafeiyu-*(N) "$MAC_RES_DIR"/dafeiyu_face.png \
      "$WIN_RES_DIR"/dafeiyu-*(N) "$WIN_RES_DIR"/dafeiyu_face.png

cp "$OUT_DIR/tuantuan-starter.zip" "$MAC_RES_DIR/"
cp "$OUT_DIR/tuantuan-complete.zip" "$MAC_RES_DIR/"
cp "$OUT_DIR/tuantuan-prompt-sheet.html" "$MAC_RES_DIR/"
cp "$APP_ROOT/shared/config/defaults.json" "$MAC_RES_DIR/"

cp "$OUT_DIR/tuantuan-starter.zip" "$WIN_RES_DIR/"
cp "$OUT_DIR/tuantuan-complete.enc" "$WIN_RES_DIR/"
cp "$OUT_DIR/tuantuan-prompt-sheet.html" "$WIN_RES_DIR/"
cp "$APP_ROOT/shared/config/defaults.json" "$WIN_RES_DIR/"

if [[ -d "$APP_ROOT/shared/icons" ]]; then
  cp "$APP_ROOT/shared/icons/"icon_*.png "$MAC_RES_DIR/"
  cp "$APP_ROOT/shared/icons/"icon_*.png "$WIN_RES_DIR/"
  rm -f "$MAC_RES_DIR/AppIcon.icns"
  if [[ -f "$APP_ROOT/shared/icons/AppIcon.ico" ]]; then
    cp "$APP_ROOT/shared/icons/AppIcon.ico" "$WIN_RES_DIR/"
  fi
fi

ls -lh "$OUT_DIR" "$WIN_RES_DIR"
echo "Done! 默认参考版解锁口令: $COMPLETE_PASSCODE"
