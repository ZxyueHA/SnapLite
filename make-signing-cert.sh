#!/bin/bash
# 生成并安装 SnapLite 用的本机自签名代码签名证书（只需运行一次）。
# 目的：让每次重新构建的 App 拥有稳定的签名身份（证书），macOS 屏幕录制授权
# 就不会因为 CDHash 变化而失效。
set -euo pipefail

CERT_NAME="SnapLite Self-Signed"
KEYCHAIN="$HOME/Library/Keychains/snaplite-signing.keychain-db"
PW_FILE="$HOME/Library/Application Support/SnapLite/signing-keychain-password"
LOGIN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "$CERT_NAME"; then
    echo "==> 签名证书已存在：$CERT_NAME"
    exit 0
fi

mkdir -p "$(dirname "$PW_FILE")"
chmod 700 "$(dirname "$PW_FILE")"
if [ ! -f "$PW_FILE" ]; then
    head -c 32 /dev/urandom | base64 | tr -d '\n' > "$PW_FILE"
    chmod 600 "$PW_FILE"
fi
PW="$(cat "$PW_FILE")"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "==> 生成自签名证书"
openssl req -x509 -newkey rsa:2048 -sha256 -nodes -days 3650 \
    -keyout "$TMP/key.key" -out "$TMP/cert.crt" \
    -subj "/CN=$CERT_NAME/O=SnapLite Local" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" \
    -addext "basicConstraints=critical,CA:false" 2>/dev/null

openssl pkcs12 -export -legacy -inkey "$TMP/key.key" -in "$TMP/cert.crt" \
    -out "$TMP/bundle.p12" -passout "pass:$PW" -name "$CERT_NAME" 2>/dev/null

echo "==> 创建专用钥匙串 $KEYCHAIN"
security delete-keychain "$KEYCHAIN" 2>/dev/null || true
security create-keychain -p "$PW" "$KEYCHAIN"
security set-keychain-settings -lut 21600 "$KEYCHAIN"
security unlock-keychain -p "$PW" "$KEYCHAIN"

echo "==> 导入证书与私钥"
security import "$TMP/bundle.p12" -k "$KEYCHAIN" -P "$PW" -T /usr/bin/codesign -A
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PW" "$KEYCHAIN" >/dev/null

# 把钥匙串加入搜索列表（保留 login.keychain-db）
EXISTING="$(security list-keychains -d user | tr -d '"' | xargs)"
if ! echo "$EXISTING" | grep -q "snaplite-signing"; then
    security list-keychains -d user -s $EXISTING "$KEYCHAIN"
fi

echo "==> 信任该证书（用户级，代码签名用途）"
security add-trusted-cert -r trustRoot -p codeSign -k "$LOGIN_KEYCHAIN" "$TMP/cert.crt" || {
    echo "!! 自动信任失败，请手动打开「钥匙串访问」，双击 $CERT_NAME，"
    echo "   展开「信任」把「代码签名」设为「始终信任」。"
}

echo "==> 完成"
security find-identity -v -p codesigning "$KEYCHAIN"
