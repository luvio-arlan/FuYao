#!/bin/zsh
# 在登录钥匙串里建一个只给扶摇签名的自签名证书，重新打包后系统仍认得它，授权不会失效。
# 只需跑一次。私钥不可导出，只有 codesign 能用；不改系统的信任设置。
# 不要了就在「钥匙串访问」里删掉 FuYao Local Signing。
set -euo pipefail
NAME="FuYao Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then echo "已经有了：$NAME"; exit 0; fi
umask 077
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cat > "$T/c.cnf" <<C
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
C
export P12_PASS="$(/usr/bin/openssl rand -hex 24)"
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 -config "$T/c.cnf" -keyout "$T/k.pem" -out "$T/c.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -name "$NAME" -inkey "$T/k.pem" -in "$T/c.pem" -out "$T/c.p12" -passout env:P12_PASS
security import "$T/c.p12" -k "$KEYCHAIN" -f pkcs12 -P "$P12_PASS" -x -T /usr/bin/codesign >/dev/null
echo "✓ 建好了：$NAME"
