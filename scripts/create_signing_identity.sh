#!/bin/zsh
# 再ビルドしても macOS の権限（画面収録・アクセシビリティ）が外れないよう、
# ローカル専用の自己署名コード署名証明書「LectureCapture Local Signing」をログインキーチェーンに作る。
#
# ad-hoc 署名では許可がバイナリのハッシュ（cdhash）に結び付くため、ビルドのたびに許可が無効になる。
# 固定の証明書で署名すると、許可は「バンドルID＋証明書」に結び付き、再ビルド後も有効なまま。
#
# 一度だけ実行する。初回の codesign 時に「キーチェーンへのアクセス」ダイアログが出たら［常に許可］を選ぶ。
# 削除する場合: キーチェーンアクセスで「LectureCapture Local Signing」の証明書と鍵を削除。
set -euo pipefail
NAME="LectureCapture Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
  echo "既に存在します: $NAME"
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cert.cnf" <<CNF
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
CNF
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
PASS="lc-$RANDOM-$RANDOM"
openssl pkcs12 -export -legacy -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
  -out "$TMP/id.p12" -passout pass:"$PASS" 2>/dev/null \
  || openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" -out "$TMP/id.p12" -passout pass:"$PASS"
security import "$TMP/id.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign
echo "作成しました: $NAME"
echo "以後 scripts/build_app.sh は自動でこの証明書で署名します。"
echo "署名方式が変わるため、初回だけ権限を許可し直してください:"
echo "  tccutil reset ScreenCapture local.lecturecapture.app; tccutil reset Accessibility local.lecturecapture.app"
