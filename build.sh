#!/bin/bash
# SnapLite 构建脚本：直接调用 swiftc，产出通用二进制 .app
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="SnapLite"
BUILD_DIR="build"
APP="$BUILD_DIR/$APP_NAME.app"
SDK="$(xcrun --show-sdk-path)"
MIN_MACOS="14.0"

rm -rf "$BUILD_DIR"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

SOURCES=(Sources/*.swift)

compile() {
  local arch="$1"
  swiftc \
    -O -whole-module-optimization \
    -target "${arch}-apple-macos${MIN_MACOS}" \
    -sdk "$SDK" \
    -swift-version 5 \
    -module-name "$APP_NAME" \
    -o "$BUILD_DIR/$APP_NAME-$arch" \
    "${SOURCES[@]}"
}

echo "==> 编译 arm64"
compile arm64

if compile x86_64; then
  echo "==> 合并通用二进制"
  lipo -create -output "$APP/Contents/MacOS/$APP_NAME" \
    "$BUILD_DIR/$APP_NAME-arm64" "$BUILD_DIR/$APP_NAME-x86_64"
else
  echo "!! x86_64 编译失败，仅使用 arm64"
  cp "$BUILD_DIR/$APP_NAME-arm64" "$APP/Contents/MacOS/$APP_NAME"
fi

strip -x -S "$APP/Contents/MacOS/$APP_NAME" 2>/dev/null || true
rm -f "$BUILD_DIR/$APP_NAME-arm64" "$BUILD_DIR/$APP_NAME-x86_64"

cp Resources/Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

SIGN_CERT="SnapLite Self-Signed"
SIGN_KEYCHAIN="$HOME/Library/Keychains/snaplite-signing.keychain-db"
PW_FILE="$HOME/Library/Application Support/SnapLite/signing-keychain-password"
if security find-identity -v -p codesigning "$SIGN_KEYCHAIN" 2>/dev/null | grep -q "$SIGN_CERT"; then
  [ -f "$PW_FILE" ] && security unlock-keychain -p "$(cat "$PW_FILE")" "$SIGN_KEYCHAIN" >/dev/null 2>&1 || true
  echo "==> 使用证书签名（重新构建后屏幕录制授权仍保留）"
  codesign --force --sign "$SIGN_CERT" --keychain "$SIGN_KEYCHAIN" "$APP" >/dev/null 2>&1 || {
    echo "!! 证书签名失败，退回 ad-hoc"
    codesign --force --sign - "$APP" >/dev/null 2>&1
  }
else
  echo "==> 未找到签名证书，改用 ad-hoc 签名（重新构建后需重新授权；可先运行 ./make-signing-cert.sh）"
  codesign --force --sign - "$APP" >/dev/null 2>&1
fi

SIZE="$(du -sh "$APP" | awk '{print $1}')"
BIN_SIZE="$(du -h "$APP/Contents/MacOS/$APP_NAME" | awk '{print $1}')"
echo "==> 完成：$APP"
echo "    应用体积 ${SIZE}，可执行文件 ${BIN_SIZE}"
echo "    $(lipo -archs "$APP/Contents/MacOS/$APP_NAME" 2>/dev/null || echo '?')"
