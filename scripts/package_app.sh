#!/bin/zsh
# 他のMacで使うための配布パッケージを作る。
#   出力: dist/LectureCapture-<版>.zip、dist/LectureCapture-<版>.dmg、
#         dist/LectureCapture.zip（版なしの名前。install.sh が「最新版」として取得する）
#   中身: Apple Silicon / Intel 両対応（ユニバーサル）の LectureCapture.app（macOS 15 以降）
#
# 署名の種類（環境変数で指定）:
#   既定             ad-hoc 署名。受け取った側では Gatekeeper に止められるため、初回だけ
#                    「システム設定 › プライバシーとセキュリティ › このまま開く」が必要（docs/DISTRIBUTION.md）。
#   SIGN_IDENTITY="Developer ID Application: 氏名 (TEAMID)"
#                    Apple Developer Program の Developer ID 証明書で署名する。
#   NOTARY_PROFILE=プロファイル名
#                    上と併用すると Apple の公証（notarization）を受けてチケットを添付する。
#                    事前に一度: xcrun notarytool store-credentials プロファイル名 --apple-id ... --team-id ...
#                    公証済みなら、受け取った側はダブルクリックだけで起動できる。
#   APP_VERSION=X.Y.Z / BUILD_NUMBER=N
#                    .app の版（CFBundleShortVersionString）とビルド番号（CFBundleVersion）を上書きする。
#                    省略時は Resources/Info.plist の値。GitHub Actions ではタグ名から設定する。
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${APP_VERSION:-$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)}"
VERSION="${VERSION#v}"
IDENTITY="${SIGN_IDENTITY:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
DIST="dist"
APP="$DIST/LectureCapture.app"
NAME="LectureCapture-$VERSION"

echo "== ビルド（arm64 / x86_64）"
for arch in arm64 x86_64; do
  swift build -c release --product LectureCapture --triple "$arch-apple-macosx15.0" --scratch-path ".build/$arch"
done

echo "== .app の組み立て"
rm -rf "$DIST"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create -output "$APP/Contents/MacOS/LectureCapture" \
  .build/arm64/release/LectureCapture .build/x86_64/release/LectureCapture
cp Resources/Info.plist "$APP/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
if [[ -n "${BUILD_NUMBER:-}" ]]; then
  plutil -replace CFBundleVersion -string "$BUILD_NUMBER" "$APP/Contents/Info.plist"
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"
lipo -info "$APP/Contents/MacOS/LectureCapture"

echo "== 署名: $IDENTITY"
if [[ "$IDENTITY" == "-" ]]; then
  codesign --force --options runtime --sign - "$APP"
else
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
fi
codesign --verify --strict --verbose=1 "$APP"

if [[ -n "$NOTARY_PROFILE" ]]; then
  if [[ "$IDENTITY" != Developer\ ID\ Application* ]]; then
    echo "公証には SIGN_IDENTITY に Developer ID Application 証明書が必要です" >&2
    exit 1
  fi
  echo "== 公証（Apple に送信して審査を待ちます）"
  ditto -c -k --keepParent "$APP" "$DIST/notarize.zip"
  xcrun notarytool submit "$DIST/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
  rm -f "$DIST/notarize.zip"
fi

echo "== zip"
ditto -c -k --keepParent "$APP" "$DIST/$NAME.zip"
cp "$DIST/$NAME.zip" "$DIST/LectureCapture.zip"

echo "== dmg"
STAGE_ROOT="$(mktemp -d)"
STAGE="$STAGE_ROOT/$NAME"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cp docs/DISTRIBUTION_README.txt "$STAGE/はじめにお読みください.txt"
# GitHub の macOS runner では hdiutil が「Resource busy」で時々失敗するため、3 回まで試す
for attempt in 1 2 3; do
  if hdiutil create -volname "LectureCapture" -srcfolder "$STAGE" -ov -format UDZO "$DIST/$NAME.dmg" >/dev/null; then
    break
  fi
  (( attempt < 3 )) || { echo "dmg を作成できませんでした" >&2; exit 1; }
  echo "hdiutil に失敗したため再試行します（$attempt 回目）" >&2
  sleep 5
done
rm -rf "$STAGE_ROOT"
if [[ -n "$NOTARY_PROFILE" ]]; then
  codesign --force --timestamp --sign "$IDENTITY" "$DIST/$NAME.dmg"
  xcrun notarytool submit "$DIST/$NAME.dmg" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DIST/$NAME.dmg"
fi

echo "== 完成"
ls -lh "$DIST"
