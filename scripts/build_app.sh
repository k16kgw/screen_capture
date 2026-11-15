#!/bin/zsh
# LectureCapture.app を組み立てる（Xcode不要。Command Line Tools の swift build を使用）
#   使い方: scripts/build_app.sh [debug|release]
#   出力:   build/LectureCapture.app
#
# 署名について:
#   既定は ad-hoc 署名（-）。ad-hoc 署名はビルドごとに署名が変わるため、
#   macOS の「画面収録」「アクセシビリティ」の許可が再ビルド後に無効になることがある。
#   その場合はシステム設定で LectureCapture をいったん削除（－）して再度許可する。
#   scripts/create_signing_identity.sh を一度実行しておくと、固定の自己署名証明書で署名され、
#   再ビルドしても権限が外れなくなる（自動で使われる）。SIGN_IDENTITY で任意の証明書も指定可能。
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
LOCAL_ID="LectureCapture Local Signing"
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  IDENTITY="$SIGN_IDENTITY"
elif security find-certificate -c "$LOCAL_ID" >/dev/null 2>&1; then
  # scripts/create_signing_identity.sh で作った固定の証明書（再ビルドしても権限が外れない）
  IDENTITY="$LOCAL_ID"
else
  IDENTITY="-"
fi

swift build -c "$CONFIG" --product LectureCapture
BIN="$(swift build -c "$CONFIG" --show-bin-path)/LectureCapture"

APP="build/LectureCapture.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/LectureCapture"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

codesign --force --deep --options runtime --sign "$IDENTITY" "$APP"
codesign --verify --verbose=1 "$APP"
echo "署名: $IDENTITY"
codesign -dr - "$APP" 2>&1 | tail -1
echo "作成しました: $APP"
echo "起動: open $APP"
